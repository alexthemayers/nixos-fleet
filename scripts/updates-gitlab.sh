#!/usr/bin/env bash
# One gitlab-ce upgrade stop on proxmox-gitlab-debian (VM 110).
#
#   BACKUPS_CONFIRMED=yes ./scripts/updates-gitlab.sh 19.2.10-ce.0
#
# The version must already be set as debian_guest_gitlab_version in
# collections/.../host_vars/proxmox-gitlab-debian.yml; this script does not
# edit it. It refuses a version that is not the next required stop (or a patch
# of the current minor), unholds gitlab-ce, runs the gitlab role, holds it
# again on any exit, then waits for readiness and for batched background
# migrations to finish. Never `apt upgrade` gitlab-ce.
# docs/runbooks/updates.md (GitLab), https://docs.gitlab.com/update/upgrade_paths/
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck source=scripts/updates-lib.sh
. scripts/updates-lib.sh

GITLAB_HOST=proxmox-gitlab-debian
# UPDATES_GITLAB_HOST_VARS overrides the path (tests).
HOST_VARS=${UPDATES_GITLAB_HOST_VARS:-collections/ansible_collections/fleet/debian_guest/inventory/host_vars/proxmox-gitlab-debian.yml}
# Required upgrade stops in GitLab 19 (docs.gitlab.com/update/upgrade_paths).
# Extend this list and the major check below when GitLab 20 stops are known.
KNOWN_MAJOR=19
STOP_MINORS="2 5 8 11"

if [ "$#" -ne 1 ]; then
	echo "usage: BACKUPS_CONFIRMED=yes $0 <version>   e.g. 19.2.10-ce.0" >&2
	exit 64
fi
target=$1
if ! printf '%s\n' "$target" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+-ce\.0$' >/dev/null; then
	echo "bad version: $target (want N.N.N-ce.0)" >&2
	exit 64
fi

# split_version <N.N.N-ce.0>: sets V_MAJOR V_MINOR V_PATCH.
split_version() {
	local base=${1%%-*}
	V_MAJOR=${base%%.*}
	V_MINOR=${base#*.}
	V_MINOR=${V_MINOR%%.*}
	V_PATCH=${base##*.}
}

# next_stop <minor>: smallest required stop minor greater than <minor>.
next_stop() {
	local s
	for s in $STOP_MINORS; do
		if [ "$s" -gt "$1" ]; then
			echo "$s"
			return 0
		fi
	done
	return 1
}

echo "== gitlab-ce -> $target on $GITLAB_HOST"

# 1. The deployed version is the one in host_vars. The role would otherwise
#    install a different version than the one this run checked.
pinned=$(awk '/^debian_guest_gitlab_version:/ { print $2 }' "$HOST_VARS")
[ "$pinned" = "$target" ] ||
	die "host_vars pins ${pinned:-nothing}, not $target. Edit debian_guest_gitlab_version first."

# 2. Stop rule.
installed=$(rsh "$GITLAB_HOST" "dpkg-query -W -f='\${Version}' gitlab-ce")
echo "installed: $installed"
split_version "$installed"
c_major=$V_MAJOR c_minor=$V_MINOR c_patch=$V_PATCH
split_version "$target"
t_major=$V_MAJOR t_minor=$V_MINOR t_patch=$V_PATCH

[ "$c_major" = "$KNOWN_MAJOR" ] && [ "$t_major" = "$KNOWN_MAJOR" ] ||
	die "no upgrade path recorded for $installed -> $target; check docs.gitlab.com/update/upgrade_paths and extend this script"
if [ "$t_minor" -eq "$c_minor" ]; then
	[ "$t_patch" -ge "$c_patch" ] || die "$target is older than the installed $installed"
else
	expected=$(next_stop "$c_minor") || die "$installed is past the last known stop"
	[ "$t_minor" -eq "$expected" ] ||
		die "from $installed the next required stop is $KNOWN_MAJOR.$expected, not $KNOWN_MAJOR.$t_minor"
fi

# 3. The hold must be in place before we touch it.
holds=$(rsh "$GITLAB_HOST" "apt-mark showhold")
printf '%s\n' "$holds" | grep -Fx gitlab-ce >/dev/null ||
	die "gitlab-ce is not held on $GITLAB_HOST; something changed the hold. Stop and look."

# 4. Backups: the runbook's three artifacts, all before the first stop.
cat <<'EOF'
Before each stop, all three must exist (docs/runbooks/updates.md, GitLab):
  1. gitlab-backup create on VM 110, then gitlab-backup-sync finished
  2. ZFS snapshot (on the proxmox host) of the GitLab and registry datasets
     (the root-dataset snapshot does not cover the loop images on NFS)
  3. a fresh dump of the gitlab database from xcloud-postgres
     (a schema migration cannot be undone by the old package)
EOF
[ "${BACKUPS_CONFIRMED:-}" = yes ] ||
	die "set BACKUPS_CONFIRMED=yes once the three backups above exist"

# gitlab-ce is held, and apt will not move a held package. Hold again on any
# exit so a failed run never leaves it open to a nightly upgrade.
rehold() {
	rsh "$GITLAB_HOST" "apt-mark hold gitlab-ce" ||
		echo "WARNING: could not re-hold gitlab-ce on $GITLAB_HOST; run apt-mark hold gitlab-ce" >&2
}
deploy_log=$(mktemp)
rsh "$GITLAB_HOST" "apt-mark unhold gitlab-ce"
trap 'rehold; rm -f "$deploy_log"' EXIT

deploy_gitlab() {
	make deploy-debian-gitlab ANSIBLE_ARGS="--tags gitlab" 2>&1 | tee "$deploy_log"
}

# no_pending_schema_migrations: true only when db:migrate:status ran and lists
# applied migrations and no `down` row. Fails closed: an error, or an empty
# listing, is not an all-clear.
no_pending_schema_migrations() {
	local out up down
	out=$(rsh "$GITLAB_HOST" "gitlab-rake db:migrate:status") || return 1
	up=$(printf '%s\n' "$out" | awk '/^ *up /{n++} END{print n+0}')
	down=$(printf '%s\n' "$out" | awk '/^ *down /{n++} END{print n+0}')
	[ "$up" -gt 0 ] && [ "$down" -eq 0 ]
}

# gitlab:db:configure holds a session-level advisory lock for the whole
# migration, and GitLab reaches Postgres through PgBouncer in transaction mode
# (raw Postgres on 5433 is closed on purpose). After a long migration the
# release can land on another server connection: "Failed to release advisory
# lock" (ConcurrentMigrationError). That aborts the rest of `gitlab-ctl
# reconfigure` after every migration has committed (19.0 -> 19.2 and 19.2 ->
# 19.5, 2026-11-08). The second run finds nothing to migrate, so it takes and
# releases the lock on one connection and finishes reconfigure. Retry once,
# and only for that signature with no schema migration pending.
if ! deploy_gitlab; then
	if grep -F 'Failed to release advisory lock' "$deploy_log" >/dev/null &&
		no_pending_schema_migrations; then
		echo "deploy failed only on the advisory-lock release; no schema migration is pending. Retrying once."
		deploy_gitlab || die "deploy failed again after the retry. Halted; gitlab-ce stays held. Read the reconfigure log."
	else
		die "deploy-debian-gitlab failed. Halted; gitlab-ce stays held. Read the output above."
	fi
fi

# 502 for about 60 s after the package restarts GitLab; the first start after
# a migration is slower.
wait_http "$GITLAB_HOST" http://localhost:8080/-/readiness 200 900 ||
	die "GitLab is not ready after $target. Halted. Read the journal and do not go to the next stop."

# Batched background migrations must finish before the next stop. The check
# counts batched migrations whose status is not finished (3) or finalized (6),
# on every database. It fails closed: an error counts as not done.
migrations_done() {
	local out
	out=$(rsh_stdin "$GITLAB_HOST" "gitlab-rails runner -" <<'RUBY'
count = 0
Gitlab::Database::EachDatabase.each_connection do |connection, _name|
  Gitlab::Database::SharedModel.using_connection(connection) do
    count += Gitlab::Database::BackgroundMigration::BatchedMigration.where.not(status: [3, 6]).count
  end
end
puts "UNFINISHED=#{count}"
RUBY
	) || return 1
	case "$out" in
	*UNFINISHED=0*) return 0 ;;
	*) return 1 ;;
	esac
}

UPDATES_POLL_INTERVAL=30 poll "$(cap 7200)" "batched background migrations finished" migrations_done ||
	die "background migrations are not finished after $target. Halted. Check Admin > Monitoring > Background migrations."

echo "OK: gitlab-ce $target ready, migrations finished, gitlab-ce held."
