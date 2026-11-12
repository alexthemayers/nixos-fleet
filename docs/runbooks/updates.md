# Runbook: updates

Cadence and reasons: [2026-11-04-update-process](../adr/2026-11-04-update-process.md).
A full reboot with no package changes: [fleet-reboot.md](fleet-reboot.md).
Rollback: [rollback.md](rollback.md).

| What | When | How |
|------|------|-----|
| Debian and Debian-Security on guests | nightly 03:30, automatic | `unattended-upgrades`; reboot slot below |
| Guest reboot after a kernel or libc update | nightly, automatic | VM 109 04:00, 110 04:20, 112 04:40, 111 05:00 |
| Third-party repos, images, `gitlab-ce`, `flake.lock` | monthly, first Tuesday | [Monthly window](#monthly-guest-window) |
| Hypervisor, then TrueNAS | quarterly, Sunday morning | [Quarterly window](#quarterly-hypervisor-window) |
| Critical CVE (kernel, QEMU, openssh, Tailscale) | within 72 hours | the same window, only that package |

Start every window after the 02:00 Postgres and 03:00 GitLab backups have
landed. Run it from the laptop, never from a CI job on the guest being
updated.

## Make targets

> **Warning.** `updates-proxmox` stops guests and reboots the hypervisor, a
> full outage of about 12 minutes. `shutdown-guests`, `shutdown-truenas`, and
> `reboot` refuse without `CONFIRM=yes`. The ad-hoc `upgrade` and `reboot`
> targets in `ansible/Makefile` are disabled: an ad-hoc dist-upgrade skips the
> snapshots and the DKMS gate.

These targets run the steps below from the laptop. Each stops at the first
failed check: no rollback and no next host. The prose below stays the source
of truth for what the gates are.

| Step | Target |
|------|--------|
| Check first | `make updates-status` (non-zero when a host is unreachable) |
| Monthly window, one guest | `make updates-guest HOST=<guest>`: snapshot, `apt-get upgrade`, `systemctl reboot` inside the guest when asked, then the verify table. On 110 it refuses unless `gitlab-ce` is held. On 112 it stops the runner and leaves it stopped when a step fails. When apt restarted `tailscaled` without a reboot and the guest has NFS mounts that require it (VM 109), it waits for MagicDNS to resolve `truenas-scale`, clears a stale Podman `alive` marker for any user with no processes, runs `reset-failed` and `start multi-user.target`, then verifies. If MagicDNS does not come back it halts |
| One `gitlab-ce` stop | `BACKUPS_CONFIRMED=yes make updates-gitlab VERSION=19.2.10-ce.0`: the version must already be in `proxmox-gitlab-debian.yml`; refuses a stop that is not next and a missing hold; unholds, runs the `gitlab` role (one retry for the advisory-lock release failure, see [GitLab](#gitlab)), holds again on any exit, waits for readiness and for batched background migrations |
| Quarterly window | `make updates-proxmox CMD=<step>`, in the order below |
| Snapshot cleanup | `make updates-snapshots CMD=list`, then `CMD=prune` (only `pre-update-*` older than 7 days) |

Quarterly steps, in order:

1. `CMD=check`: the `--check --diff` run.
2. `CMD=snapshot`: one ZFS snapshot,
   `ssd/proxmox/storage-pool@pre-update-hv-<date>`, covering the raw roots
   of VMs 109 to 112. The TrueNAS config export, other dataset snapshots,
   and the scrub check are still by hand.
3. `CMD=upgrade`: refuses without today's snapshots and runs only
   `--tags apt_upgrade`.
4. `CMD=dkms-gate`: every DKMS module installed for the newest kernel,
   `dpkg --audit` empty, and `vmlinuz`, `initrd.img`, and a `grub.cfg` entry
   for it. `DKMS_IGNORE="<module>"` skips a module that is unused (say so in
   the log); nothing else.
5. `CONFIRM=yes CMD=shutdown-guests`: 112, 111, 110, 109. TrueNAS stays up.
6. A TrueNAS update, when due, goes here in the web UI. Wait until
   `qm guest exec 100 -- /usr/sbin/zfs list -H -o name ssd` answers from the
   hypervisor and NFS is up (TrueNAS has no SSH service; port 22 is closed).
7. `CONFIRM=yes CMD=shutdown-truenas`, then `CONFIRM=yes CMD=reboot`. It
   refuses while any VM runs and waits for a new boot id.
8. `CMD=start-guests` when `onboot` raced the NFS mount (see
   [proxmox-hardware-crash.md](proxmox-hardware-crash.md)): it starts VM 100,
   waits for `truenas-storage`, then starts what is not running.
9. `CMD=verify`: running kernel is the newest installed, 16 VFs, iGPU on
   `vfio-pci`, `qm list`, every guest's verify table, and
   `node_hardware_pci_driver_bound`.

`make test-updates-scripts` covers the refusal paths with a fake `ssh`; it
runs in `make ci`.

## Check first

Open the `Updates and reboots (alerts)` dashboard (`fleet-updates`), run
`make updates-status`, or:

```bash
for h in proxmox proxmox-applications-debian proxmox-gitlab-debian \
         proxmox-observability-debian proxmox-dev; do
  echo "== $h"
  ssh root@$h 'apt-get update -qq; apt list --upgradable 2>/dev/null | grep -v Listing;
    test -f /var/run/reboot-required && echo REBOOT-REQUIRED; uname -r; apt-mark showhold'
done
```

Stop if an alert is firing that the window would make worse (`ServiceDown`,
`BackupJobFailed`, a Postgres or NFS alert).

## Monthly guest window

One guest at a time, in this order: cloud hosts (below), 109, 110, 112, 111.
111 goes last so Prometheus and Grafana can watch the others restart.

1. **Snapshot** the guest root. `make updates-guest` does this before apt:
   `ssd/proxmox/storage-pool@pre-update-<vmid>-<date>`, through
   `qm guest exec 100 -- /usr/sbin/zfs snapshot`. The snapshot is
   crash-consistent. Proxmox cannot snapshot the raw file. Delete it
   after a week with `/usr/sbin/zfs destroy` on that dataset
   (`make updates-snapshots CMD=prune` does this). To put one disk back,
   follow [Restore one guest root](#restore-one-guest-root).
2. **Upgrade:** `ssh root@<guest> 'apt-get update && apt-get -y upgrade'`.
   This includes Tailscale, Vector, and GitLab Runner. `gitlab-ce` stays held
   (see below).
3. **Reboot** if `/var/run/reboot-required` exists:
   `ssh root@<guest> systemctl reboot`. Do not use `qm reboot`: it can hang
   and leave a lock (VM 110, 2026-11-04).
4. **Verify** with the table below, then go on to the next guest.

For VM 112 pause the runner first (`systemctl stop gitlab-runner`, which
lets no new job start; wait for running jobs) and start it again after.

### Verify, per guest

| VM | Check | Healthy |
|----|-------|---------|
| 109 | `ssh root@proxmox-applications-debian curl -s -o /dev/null -w '%{http_code}' localhost:9000/health/ready` (Keycloak), and `https://jellyfin.alexmayers.co.za/web/` | 200 |
| 110 | `ssh root@proxmox-gitlab-debian curl -s -o /dev/null -w '%{http_code}' localhost:8080/-/readiness` | 200. It is 502 for about 60 s after boot |
| 111 | on the guest: `curl -s localhost:9090/-/ready`, `curl -s localhost:3100/ready`, `curl -s localhost:3000/api/health` | 200. Loki is 503 for up to 3 minutes after boot |
| 112 | `ssh root@proxmox-dev nix --version`, `systemctl is-active gitlab-runner` | active |
| all | `systemctl --failed`, and `up{host="<guest>"}` in Prometheus | none failed, all 1 |

Then check that `HostRebootRequired` is clear.

### Restore one guest root

The snapshot is crash-consistent. Stop the guest first so QEMU is not
holding the raw file. The clone must not inherit the dataset's
mountpoint (`/mnt/ssd/proxmox/storage-pool`, `snapdir=hidden`). Checked
2026-11-11.

```bash
ssh root@proxmox 'qm shutdown <vmid> --timeout 120'
ssh root@proxmox 'qm guest exec 100 --timeout 60 -- /usr/sbin/zfs clone \
  -o mountpoint=/mnt/ssd/proxmox/restore-<vmid> \
  ssd/proxmox/storage-pool@pre-update-<vmid>-<date> \
  ssd/proxmox/restore-<vmid>'
ssh root@proxmox 'qm guest exec 100 --timeout 3600 -- cp -a \
  /mnt/ssd/proxmox/restore-<vmid>/images/<vmid>/vm-<vmid>-disk-0.raw \
  /mnt/ssd/proxmox/storage-pool/images/<vmid>/vm-<vmid>-disk-0.raw'
ssh root@proxmox 'qm guest exec 100 --timeout 60 -- /usr/sbin/zfs destroy \
  ssd/proxmox/restore-<vmid>'
ssh root@proxmox 'qm start <vmid>'
```

The `cp` runs on TrueNAS, disk to disk. Do not destroy the clone until
that copy has finished. `qm guest exec` returns when the command exits.

### Container images

Images are pinned by digest in the `apps` and `observability` role defaults
(`debian_guest_obs_images` and `debian_guest_podman_apps`). The comment beside
each digest is the tag it was resolved from; keep the two together. Read the
running version first (OCI `version` label, or the app's own version endpoint,
for example Prometheus `/api/v1/status/buildinfo`), check upstream for a newer
tag, resolve that tag's manifest digest, and change both. Immich pins the
linux/amd64 child manifest, not the index, so the OpenVINO build matches the
host. Stateful apps (Immich, Keycloak, Vikunja, Vaultwarden, Actual, Jellyfin)
stay within their major; the arr apps are bumped across a major only on
purpose. Jellyfin's date-stamped tags are its unstable stream, not releases.
Before a bump, dump the app's Postgres database and tar the SQLite or file
data dirs (Vaultwarden, Actual) off the VM. Then apply the role tag for that
app: `make deploy-debian-guest ANSIBLE_ARGS="--tags <app>"`. The role pulls the
new digest first, as the app user with `TMPDIR=/var/tmp`, but it does not
restart the unit: run `systemctl restart <unit>` afterwards and check the
running digest. The pull has to happen outside the unit because the unit's
`TMPDIR` is a tmpfs that counts against `MemoryHigh`: Vaultwarden's 128M cap
throttled an in-unit pull to a standstill for 7 minutes on 2026-11-08 (41k
`memory.high` events in `memory.events`; the same pull took 7 s outside).
`scripts/test_apps_image_pull.py` guards it. Tdarr's node run script
and `tdarr_require_patch.js` track the pinned image. On a Tdarr digest
bump, diff the image's `/etc/services.d/tdarr_node/run` against
`tdarr_node_run` (the fleet copy omits `s6-setuidgid`), and confirm a
custom-function job still loads `./tdarr-workDir2-<job>/.../script.js`.
`NODE_OPTIONS` applies to every Node process in that container. The
hook only rewrites a require id that contains `tdarr-workDir` and ends
in `/script.js`. If a unit had to be killed and
`podman` then fails with `cannot re-exec process to join the existing user
namespace`, `/run/user/<uid>/libpod/tmp/pause.pid` names a dead PID: remove it,
and only when `pgrep -u <user>` finds nothing. Each app user keeps
its own Podman store, so old images pile up: after a bump run
`podman image prune -a` as that user. VM 109's root was 96% full on a 35 GiB
disk on 2026-11-04 (`NodeFilesystemAlmostOutOfSpace`); it is now 100 GiB
(`debian_guest_disk_gb`). Apt still needs room to unpack.
Before raising a
memory cap compare live RSS with the row in [memory.md](../memory.md). Grafana
stalled at a 512 MiB `MemoryHigh` for exactly that reason.

### GitLab

`gitlab-ce` is held at the version in `proxmox-gitlab-debian.yml`. Never
`apt upgrade` it. Follow GitLab's upgrade path for the next required stop,
and before you start:

1. `gitlab-backup create` on VM 110, then wait for `gitlab-backup-sync`.
2. A ZFS snapshot on TrueNAS of the GitLab and registry datasets. The
   root-dataset snapshot does not cover the loop images on NFS. TrueNAS has no SSH
   service, so run `zfs` inside VM 100 through the guest agent from the
   hypervisor (read-only `zfs list` checked 2026-11-08):
   `ssh root@proxmox 'for ds in ssd/gitlab ssd/container-registry; do qm guest exec 100 -- /usr/sbin/zfs snapshot $ds@pre-gitlab-<version>-<date>; done'`.
   List them with `qm guest exec 100 -- /usr/sbin/zfs list -t snapshot -H -o name -r ssd/gitlab ssd/container-registry`.
3. A fresh dump of the `gitlab` database from `xcloud-postgres`. A schema
   migration cannot be undone by the old package ([restore-gitlab.md](restore-gitlab.md)).
   Stream it to the builder and read its table of contents back (about 190 MB
   of database, 20 MB dump):
   `ssh root@xcloud-postgres 'sudo -u postgres pg_dump -p 5433 -h /run/postgresql -Fc gitlab' | ssh root@proxmox-dev 'cat > /root/pre-update-dumps/gitlab-before-<version>-<date>.dump'`,
   then `pg_restore -l` on the Postgres host (`proxmox-dev` has no
   `pg_restore`) must list `projects`, `users`, and `schema_migrations`.

Then change `debian_guest_gitlab_version`, `apt-mark unhold gitlab-ce`,
`make deploy-debian-gitlab ANSIBLE_ARGS="--tags gitlab"`, and hold it again
(`make updates-gitlab` does all of it).

The deploy can fail after every migration committed with
`ActiveRecord::ConcurrentMigrationError ... Failed to release advisory lock`
and an aborted `gitlab-ctl reconfigure`. GitLab takes a session-level lock for
the migration, and PgBouncer runs `gitlab` in transaction mode
([services/postgres.md](../services/postgres.md); raw Postgres on 5433 stays
closed), so the release can land on another server connection. It happened on
both 19.0 to 19.2 and 19.2 to 19.5 (2026-11-08). `make updates-gitlab` retries
the deploy once, and only when the output has that message and
`gitlab-rake db:migrate:status` lists applied migrations and no `down` row. The
retry has nothing to migrate and finishes reconfigure. Any other failure, a
pending migration, or a second failure halts with `gitlab-ce` held.

### Nix hosts

`nix flake update` on a branch, merge to `main` when the CI gate is green,
then deploy from `proxmox-dev` (`make deploy-host HOST=…` /
`./scripts/deploy-host.sh`). The NixOS hosts are `xcloud-caddy`,
`xcloud-postgres`, and `gaming`.
Do `xcloud-postgres` and `xcloud-caddy` one at a time: both are single
points of failure. Reboot only for a kernel change.

After each switch, restart `prometheus-smokeping-exporter` once `tailscaled`
has settled (`restartIfChanged = false`, so the switch leaves the old binary
running;
[2026-11-08-smokeping-no-restart-on-switch](../adr/2026-11-08-smokeping-no-restart-on-switch.md)),
and read the journal for the units you changed.

Build both closures on the builder before activating either: a nixpkgs bump
can change the Caddy plugin hash in `config/caddy-package.nix` (the build
fails with `hash mismatch ... caddy-src-with-plugins`; take the `got:` hash).
After switching `xcloud-postgres`, check for a glibc move: if
`PostgresCollationVersionMismatch` fires or the journal says `collation
version mismatch`, follow
[Collation after a glibc bump](../services/postgres.md#collation-after-a-glibc-bump)
before any GitLab stop, whose migrations build indexes.

## Quarterly hypervisor window

Expect 10 to 12 minutes with every service down (2026-11-04: about 5 for
the guests to shut down, 2 for the host to boot, TrueNAS then a 90 s delay
(`startup order=1,up=90`), then 109 to 112, and Loki ready 3 minutes later).

1. Check [the pending list](#check-first), the alerts, and that last night's
   backups landed. Tell anyone who uses Jellyfin.
2. Snapshot the guest roots
   (`make updates-proxmox CMD=snapshot`, one ZFS snapshot
   `ssd/proxmox/storage-pool@pre-update-hv-<date>`). Export the TrueNAS
   config and check that the last scrub was clean. Snapshot the other
   datasets on TrueNAS (the hypervisor has no ZFS pool; TrueNAS has no
   SSH, so use `qm guest exec 100 -- /usr/sbin/zfs ...` as in
   [GitLab](#gitlab)).
3. `make proxmox-host-check`. **Do not pass `--tags packages` or any tag
   that includes the `packages` role: the `apt_upgrade` task inherits that
   tag and runs a full `dist-upgrade`.** Run the upgrade on purpose:
   `cd ansible && ansible-playbook -i inventory/proxmox.ini proxmox.yml --tags apt_upgrade`.
4. **DKMS gate.** `ssh root@proxmox 'dkms status; dpkg --audit'`. Every
   module must show `installed` for the new kernel and `dpkg --audit` must be
   empty. A DKMS failure aborts the kernel postinst: the package stays half
   configured and `update-grub` still lists a kernel with no initrd. Do not
   reboot like that. Rebuild the module, or if the module is unused finish
   with the dkms hook disabled and say so in the log.
   `r8125` is needed. The host binds the iGPU with `vfio-pci`, so
   `i915-sriov-dkms` is not used at runtime.
5. `proxmox-boot-tool` is not used. GRUB boots the newest kernel
   (`GRUB_DEFAULT=0`) and there is no console: keep the previous kernel
   installed and confirm the new one has an `initrd.img-*` file and a
   `grub.cfg` entry before the reboot.
6. Stop the guests in reverse order (`qm shutdown <vmid> --timeout 120`):
   112, 111, 110, 109, then 100. Then `ssh root@proxmox reboot`. A host with
   `onboot` set starts them again in order.
7. **Verify:**
   * `uname -r` is the new kernel, `pveversion` is current
   * SR-IOV VFs exist: `cat /sys/class/net/enp2s0f1np1/device/sriov_numvfs`
     is 16. Do not count `enp2s0f1v*` netdevs: VFs held by running VMs are on
     `vfio-pci` and have none (11 netdevs is normal with five VFs passed through)
   * the iGPU is bound: `lspci -nnk -s 00:02.0` shows `vfio-pci`, and the
     `node_hardware_pci_driver_bound{device_name="igpu"}` series is 1
   * `qm list` shows 100 and 109 to 112 running, and VMs 101, 102, 103, 106
     stay absent
   * the per-guest table above, and the `fleet-hardware` dashboard
8. VMs that were running during the upgrade still run the old QEMU. They pick
   up the new one with the reboot above. `qm reboot` does not.

Roll back with the previous kernel from the GRUB menu at the console, or
`qm rollback <vmid> pre-update-<date>` for a guest.

### TrueNAS

A TrueNAS update is the same outage with the guests stopped first: step 6
without the reboot, update VM 100, then start 100 and wait until `ssh
root@truenas-scale true` and NFS answer before starting 109 to 112.

## Out of band (critical CVE)

Update only the affected package set on the affected host, with the monthly
verify table. `HostSecurityUpdatesPending` reaches you after three days if
you miss it.

## Refresh a pinned vendor key

`get_url` fails with a checksum mismatch when a vendor rotates an APT
signing key ([ADR](../adr/2026-11-06-pin-ansible-downloads.md)). Treat the
failure as a stop, not a nuisance:

1. Fetch the key from the vendor's documented install page, not from the
   failing deploy. Compare the fingerprint with the vendor's published one
   (`gpg --show-keys <file>`).
   Expected key IDs: Tailscale `458CA832957F5868`, GitLab and GitLab
   Runner (packagecloud) `3F01618A51312F3F`, Datadog (Vector)
   `E6266D4AC0962C7D`. A different ID is a stop, not a refresh. If a key changes, update this
   list and the hash together.
2. Hash it: `curl -fsSL <url> | sha256sum`.
3. Update the hash where it is pinned and run `make check-ansible-downloads`:
   - guests: `debian_guest_*_key_sha256` in
     `collections/ansible_collections/fleet/debian_guest/inventory/group_vars/all.yml`
     (Tailscale, GitLab and GitLab Runner share one key, Vector uses Datadog's)
   - hypervisor: the `sha256` next to each key in
     `ansible/roles/apt_repos/tasks/main.yml`
4. Redeploy and confirm `apt update` succeeds on the host.

Collections are pinned in both `requirements.yml` files. Bump them together
with a green `make ansible-lint`.

## Alerts

[prometheus.md](../services/prometheus.md#alerting) lists `updates`:
`HostSecurityUpdatesPending`, `HostRebootRequired`, `HostUpdatesStale`,
`HypervisorUpdatesStale`, `HostAptCacheStale`.
