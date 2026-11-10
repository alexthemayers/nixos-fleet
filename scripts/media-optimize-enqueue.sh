#!/usr/bin/env bash
# Decide whether one Movies/Shows file should be encoded.
# Does not encode unless MEDIA_OPTIMIZE_AUTO=1.
#
# Radarr/Sonarr custom-script environment is accepted
# (radarr_moviefile_path, sonarr_episodefile_path, *_quality).
# A file already in the fleet format is skipped even when the quality
# label still says Remux, so a finished encode is not queued again.
set -euo pipefail

DIR=$(cd "$(dirname "$0")" && pwd)
FILE=${radarr_moviefile_path:-${sonarr_episodefile_path:-}}
QUALITY=${radarr_moviefile_quality:-${sonarr_episodefile_quality:-}}
EVENT=${radarr_eventtype:-${sonarr_eventtype:-}}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --file) FILE=${2:?}; shift 2 ;;
    --quality) QUALITY=${2:-}; shift 2 ;;
    -h|--help)
      echo "usage: media-optimize-enqueue.sh [--file PATH] [--quality NAME]" >&2
      exit 0
      ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [[ "$EVENT" == "Test" ]]; then
  exit 0
fi
if [[ -z "$FILE" ]]; then
  echo "--file is required (or an *arr moviefile/episodefile path)" >&2
  exit 2
fi

set +e
"$DIR/media-optimize-encode.sh" --check --file "$FILE"
rc=$?
set -e
if [[ "$rc" -eq 0 ]]; then
  echo "skip $FILE"
  exit 0
fi
if [[ "$rc" -ne 10 ]]; then
  exit "$rc"
fi
echo "encode $FILE (${QUALITY:-format does not meet the fleet target})"
if [[ "${MEDIA_OPTIMIZE_AUTO:-}" != 1 ]]; then
  echo "auto-enqueue is off; not encoding"
  exit 0
fi
exec "$DIR/media-optimize-encode.sh" --detach --file "$FILE"
