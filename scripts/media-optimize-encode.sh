#!/usr/bin/env bash
# Encode one Movies/Shows file to the fleet HEVC target on the apps host.
#
# Usage:
#   media-optimize-encode.sh --file PATH [--check]
#   media-optimize-encode.sh --file PATH --seconds 20
#   media-optimize-encode.sh --file PATH --dry-run
#   media-optimize-encode.sh --file PATH --detach
#
# --check prints the decision and does not encode (exit 10 = needs encode).
# --seconds limits the encode and never replaces the source.
# --dry-run encodes the whole file into the work dir and does not replace.
# --detach survives SSH disconnect (systemd-run). Default is the foreground.
#
# The source is unlinked only after ffprobe verification. A hardlink from
# the download directory (nlink > 1) keeps seeding. PGS is not copied.
set -euo pipefail

HOST=${HOST:-proxmox-applications-debian}
# Keep in sync with debian_guest jellyfin image in roles/apps/defaults/main.yml.
IMAGE=docker.io/jellyfin/jellyfin@sha256:fea863d0cd9ec445985d9c75fc6ed64e38a1d2766cf0c250a33d553f4fc1b771
WORK=/mnt/nfs/jellyfin/cache/optimize-work
FAILED=$WORK/failed
JELLYFIN_UID=3003

usage() {
  sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
}

FILE=
CHECK=0
DRY_RUN=0
DETACH=0
SECONDS_LIMIT=
ORIG_ARGS=("$@")

while [[ $# -gt 0 ]]; do
  case "$1" in
    --file)
      FILE=${2:?--file needs a path}
      shift 2
      ;;
    --check) CHECK=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --detach) DETACH=1; shift ;;
    --seconds)
      SECONDS_LIMIT=${2:?--seconds needs a number}
      shift 2
      ;;
    -h|--help) usage; exit 0 ;;
    *)
      echo "unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ -z "$FILE" ]]; then
  echo "--file is required" >&2
  usage >&2
  exit 2
fi

SCRIPT_PATH=$0
if [[ "$SCRIPT_PATH" != /* ]]; then
  SCRIPT_PATH=$(cd "$(dirname "$SCRIPT_PATH")" && pwd)/$(basename "$SCRIPT_PATH")
fi
SCRIPT_DIR=$(dirname "$SCRIPT_PATH")

if [[ "${MEDIA_OPTIMIZE_LOCAL:-}" != 1 && ! -d /mnt/nfs/media ]]; then
  remote=$(ssh -o BatchMode=yes -o ConnectTimeout=15 "root@${HOST}" mktemp -d /tmp/media-optimize.XXXXXX)
  COPYFILE_DISABLE=1 tar --format=ustar -C "$SCRIPT_DIR" -cf - media-optimize-encode.sh media_optimize_plan.py \
    | ssh -o BatchMode=yes "root@${HOST}" tar -C "$remote" -xf -
  # shellcheck disable=SC2029 # remote bash runs this script; expand the path here
  exec ssh -o BatchMode=yes "root@${HOST}" \
    "MEDIA_OPTIMIZE_LOCAL=1 bash $(printf '%q' "$remote/media-optimize-encode.sh") $(printf '%q ' "${ORIG_ARGS[@]}")"
fi

PLAN=$SCRIPT_DIR/media_optimize_plan.py
if [[ ! -f "$PLAN" ]]; then
  echo "missing $PLAN" >&2
  exit 1
fi

case "$FILE" in
  /mnt/nfs/media/movies/*|/mnt/nfs/media/series/*) ;;
  *)
    echo "refusing path outside /mnt/nfs/media/movies or series: $FILE" >&2
    exit 1
    ;;
esac

if [[ ! -f "$FILE" ]]; then
  echo "not a file: $FILE" >&2
  exit 1
fi

if [[ -z "${MEDIA_OPTIMIZE_CGROUP:-}" && -z "${INVOCATION_ID:-}" ]]; then
  systemctl reset-failed media-optimize >/dev/null 2>&1 || true
  run=(systemd-run --collect --unit=media-optimize
    --property=MemoryMax=2G
    --property=Nice=10
    --property=IOSchedulingClass=idle
    --setenv=MEDIA_OPTIMIZE_CGROUP=1
    --setenv=MEDIA_OPTIMIZE_LOCAL=1
    --working-directory=/
    bash "$SCRIPT_PATH" "${ORIG_ARGS[@]}")
  if [[ "$DETACH" -eq 1 ]]; then
    "${run[@]}"
    echo "media-optimize started (journalctl -u media-optimize)"
    exit 0
  fi
  systemd-run --pipe --wait --collect --quiet --unit=media-optimize \
    --property=MemoryMax=2G \
    --property=Nice=10 \
    --property=IOSchedulingClass=idle \
    --setenv=MEDIA_OPTIMIZE_CGROUP=1 \
    --setenv=MEDIA_OPTIMIZE_LOCAL=1 \
    --working-directory=/ \
    bash "$SCRIPT_PATH" "${ORIG_ARGS[@]}"
  exit $?
fi

exec 9>/var/lock/media-optimize.lock
if ! flock -n 9; then
  echo "another media-optimize encode is running" >&2
  exit 1
fi

mkdir -p "$WORK" "$FAILED"
chmod 0777 "$WORK" "$FAILED"

ffprobe_to() {
  local dest=$1
  shift
  runuser -u jellyfin -- env \
    XDG_RUNTIME_DIR=/run/user/$JELLYFIN_UID \
    HOME=/var/lib/jellyfin \
    podman --cgroup-manager=cgroupfs run --rm \
    --userns=keep-id \
    --group-add=keep-groups \
    --device=/dev/dri/renderD128 \
    --security-opt=label=disable \
    -v /mnt/nfs/media:/mnt/nfs/media:ro \
    -v "$WORK:$WORK" \
    --entrypoint /usr/lib/jellyfin-ffmpeg/ffprobe \
    "$IMAGE" \
    -v error -show_format -show_streams -of json "$@" >"$dest"
}

probe=$WORK/source.json
ffprobe_to "$probe" "$FILE"

set +e
decision=$(python3 "$PLAN" decide <"$probe")
decide_rc=$?
set -e
reason=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["reason"])' <<<"$decision")
echo "decision: $reason"
if [[ "$CHECK" -eq 1 ]]; then
  exit "$decide_rc"
fi
if [[ "$decide_rc" -eq 0 ]]; then
  if [[ "$reason" == "meets fleet encode" ]]; then
    echo "already meets the fleet encode; not encoding"
  else
    echo "not encoding: $reason"
  fi
  exit 0
fi
if [[ "$decide_rc" -ne 10 ]]; then
  echo "planner failed ($decide_rc): $decision" >&2
  exit 1
fi

height=$(python3 -c 'import json,sys; streams=json.load(sys.stdin)["streams"];
v=next(s for s in streams if s.get("codec_type")=="video"); print(v.get("height") or 2160)' <"$probe")
final_base=$(python3 "$PLAN" name --file "$FILE" --height "$height")
final_dir=$(dirname "$FILE")
final=$final_dir/$final_base
work_out=$WORK/encode.mkv

arg_cmd=(python3 "$PLAN" args --src "$FILE" --output "$work_out")
if [[ -n "$SECONDS_LIMIT" ]]; then
  arg_cmd+=(--seconds "$SECONDS_LIMIT")
fi
mapfile -t ff_args < <("${arg_cmd[@]}" <"$probe" | python3 -c 'import json,sys; print("\n".join(json.load(sys.stdin)))')

rm -f "$work_out"
echo "encoding to $work_out"
runuser -u jellyfin -- env \
  XDG_RUNTIME_DIR=/run/user/$JELLYFIN_UID \
  HOME=/var/lib/jellyfin \
  podman --cgroup-manager=cgroupfs run --rm \
  --userns=keep-id \
  --group-add=keep-groups \
  --device=/dev/dri/renderD128 \
  --security-opt=label=disable \
  -v /mnt/nfs/media:/mnt/nfs/media:ro \
  -v "$WORK:$WORK" \
  --entrypoint /usr/lib/jellyfin-ffmpeg/ffmpeg \
  "$IMAGE" \
  "${ff_args[@]}"

out_probe=$WORK/output.json
ffprobe_to "$out_probe" "$work_out"
verify_cmd=(python3 "$PLAN" verify --source "$probe")
if [[ -n "$SECONDS_LIMIT" ]]; then
  verify_cmd+=(--seconds "$SECONDS_LIMIT")
fi
verify=$("${verify_cmd[@]}" <"$out_probe")
ok=$(python3 -c 'import json,sys; print("yes" if json.load(sys.stdin)["ok"] else "no")' <<<"$verify")
why=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["reason"])' <<<"$verify")
if [[ "$ok" != yes ]]; then
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  mv -f "$work_out" "$FAILED/${stamp}.mkv"
  python3 - <<PY
import os, pathlib
failed = pathlib.Path("$FAILED")
files = sorted(failed.glob("*.mkv"), key=lambda p: p.stat().st_mtime)
while len(files) > 2:
    files.pop(0).unlink()
total = sum(p.stat().st_size for p in files)
limit = 100 * 1024 ** 3
while files and total > limit:
    victim = files.pop(0)
    total -= victim.stat().st_size
    victim.unlink()
PY
  echo "verify failed: $why (source left in place)" >&2
  exit 1
fi
echo "verify: $why"

if [[ -n "$SECONDS_LIMIT" || "$DRY_RUN" -eq 1 ]]; then
  echo "left encode at $work_out (source unchanged)"
  exit 0
fi

if [[ -e "$final" && "$final" != "$FILE" ]]; then
  echo "refusing to overwrite $final" >&2
  exit 1
fi
partial=$final_dir/.${final_base}.partial
cp -f "$work_out" "$partial"
chown --reference="$FILE" "$partial"
chmod --reference="$FILE" "$partial"
src_stem=$(basename "$FILE")
src_stem=${src_stem%.*}
final_stem=${final_base%.*}
shopt -s nullglob
for side in "$final_dir/$src_stem".*; do
  [[ -f "$side" ]] || continue
  [[ "$side" == "$FILE" ]] && continue
  dest=$final_dir/$final_stem${side#"$final_dir/$src_stem"}
  if [[ -e "$dest" ]]; then
    echo "refusing to overwrite sidecar $dest" >&2
    exit 1
  fi
  mv -- "$side" "$dest"
done
shopt -u nullglob
rm -f -- "$FILE"
mv -- "$partial" "$final"
rm -f "$work_out" "$probe" "$out_probe"
echo "replaced with $final"
echo "sidecars that shared the old basename were renamed with it"
echo "refresh this title in Radarr or Sonarr so the library path updates"
