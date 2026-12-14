# Decisions

Decisions that still constrain work, one line each, with the reason. Older
ADRs live in git history (`git log -- docs/adr`). Add a row when you make a
decision a future reader would find surprising.

| Decision | Why |
|---|---|
| No WAF at the edge (Coraza removed 2026-12-11). | In DetectionOnly it blocked nothing, cost CPU on the 1-vCPU edge on every request, and stalled git packs and registry uploads; blocking mode false-positived on Grafana, GitLab and Immich. |
| The edge dials container apps through a compressing Caddy in the container (`app.port + 10000`). | Most apps send uncompressed text over the WAN tailnet leg; one Caddy covers them all. It passes `X-Forwarded-For` through, so apps must trust `127.0.0.1`. |
| oauth2-proxy is opt-in per vhost (`forwardAuth` / `hybridForwardAuth`), not fleet-wide. | Most apps have their own Keycloak OIDC. |
| Grafana `/api/*` with `Authorization: Bearer` skips forward-auth (`edge.apiBearerBypass`). | MCP and API clients send Bearer tokens; the UI keeps both gates. |
| Prometheus UI is public behind forward-auth for group `grafana admin`; Alertmanager is tailnet-only. | Prometheus has no login of its own. |
| No internal load balancer: Caddy and clients dial the serving host directly. | Replicas shared power, CPU and NFS, so an LB bought nothing. |
| `xcloud-caddy` and the Proxmox host are accepted single points of failure. | Home server; no HA. |
| No Attic or private cache. Hosts substitute from `cache.nixos.org`; deploys build on the builder and `nix copy` with deploy-rs. | Small VMs OOM building locally; the public cache is enough. |
| CI is lint only; merging deploys nothing. The operator runs `make deploy*`. | Production changes stay an explicit action. |
| The Proxmox host is Ansible (`ansible/`), with no secrets. | It is plain Debian; secrets belong to the container (sops). |
| Keycloak uses realm `master`; `/admin*` is aborted at the edge unless from `100.64.0.0/10`. | Admin console must not face the internet. |
| App access is Keycloak groups → client roles `<app>:<level>`; each gated client has its own browser flow that denies users without the app's lowest role. Nothing app-related is in `default-roles-master`. | Accounts for friends and family start with no access; membership lives in Keycloak, not in each app. |
| Jellyfin users get `InvalidAuthProvider`: SSO and Quick Connect only. | SSO users have no password, and Jellyfin accepts an empty one. |
| Jellyfin config files are managed from the repo (`services/jellyfin/`); new SSO CanonicalLinks are merged back by hand. | UI changes otherwise vanish on restart; links are runtime identity. |
| Jellyfin transcode throttling stays on (180 s delay, 720 s segment keep). | Stops transcodes racing ahead and filling the cache. |
| Radarr/Sonarr own acquisition, write NFO files and refresh Jellyfin; Bazarr writes external `.srt`. Anime and Documentaries keep sidecar NFOs. | *arr has the TMDB/TVDB match; Jellyfin sees imports without a scan. |
| Media is stored as AV1 (≤40 Mbps) with Opus 5.1 + stereo. Flow: `docs/services/tdarr.md`. | Browsers Direct Play AV1. |
| Postgres runs in the proxmox container (peer auth over the socket, no PgBouncer); `xcloud-postgres` was retired 2026-12-11. | 21 ms to the cloud cost GitLab ~20 ms of each 23 ms query, at ~60 queries a request. The dumps now share a box with the data. |
| Tdarr's cache is on `hdd/media` itself, and its flow replaces originals without a backup copy; `hdd`'s daily snapshot is at 23:30, before the 00:00 run. | Same dataset, so a replace is a rename: each encode is written to the HDDs once, as with the old SSD cache plus a copy, but without the copy's 37 GiB burst of ZFS write buffers (2026-12-13). The health check now reads from the HDDs. The snapshot keeps originals 7 days. |
| Sonarr, Radarr, Lidarr and Bazarr levels (`<app> reader`, `editor`, `admin`) are enforced at the edge by method and path (`edge.levels`); Tdarr has `tdarr admin` only. | The apps have no roles of their own. Tdarr's UI reads and writes through the same POST. |
| Oauth2-proxy's Redis is on `xcloud-caddy` (loopback); Vikunja has none. | It sits beside its only client. Vikunja needs Redis only for several instances. |
| Postgres collation drift after a glibc bump is alerted and fixed with targeted `REINDEX INDEX CONCURRENTLY`. | Only the affected indexes need rebuilding. |
| Logs ship with Vector (not Alloy); one pipeline in `config/vector/` used by Nix and Ansible. | Smaller, disk-buffered, one source. |
| Prometheus and Loki keep 62 days on local disk; no object store. | Garage and Mimir were removed as overhead. |
| Host and container (`nix flake update`) update by hand. | A host reboot takes everything down. |
| The LAN router reboots only on request, via `make reboot-router`, one login attempt. | Three failed logins lock the account. |
| Every Ansible download is checksum-pinned; collections are version-pinned. | A changed upstream file fails closed. |
| `gaming` runs only Vector (no exporters, pings or iperf mesh) and is not scraped; `m3pro` is excluded from packet-loss and target-down alerts. | Desktops sleep. |
| ntfy JSON `priority` is an integer; `click` only for absolute URLs. | ntfy rejects anything else. |
| rustfin is public; password sign-in only from the tailnet, everyone else through Keycloak (`rustfin:user`). | 0.4.0 hardens it for the WAN (rustfin ADR 0073); the tailnet password is the way in when Keycloak is down. |
| Smokeping exporter has `restartIfChanged = false`. | A `tailscaled` restart during a switch made it fail activation. |
| Apps run in one NixOS systemd-nspawn container on the host, not VMs. | One Nix config, no VM overhead, the iGPU without passthrough. |
| The host keeps Proxmox's kernel and ZFS packages; the rest of PVE is removed. | Prebuilt ZFS matched to a newer kernel (Arrow Lake iGPU on `xe`); stock Debian means `zfs-dkms` on a host with no console. |
| The host imports the ZFS pools itself; TrueNAS (VM 100) is retired. Container paths stay `/mnt/nfs/*` (now binds). | NFS to a VM on the same box was overhead; apps store absolute paths. |
| No Time Machine share and no offsite backup (B2 syncs were already off). | Operator's call, 2026-12-06; revisit offsite later. |
| Sanoid snapshots every dataset daily, 7 kept, media included. | Operator's call, 2026-12-06: undo for deletes; deleted media frees its space a week later. |
| The container is deployed by `scripts/deploy-container.sh` on the host, not deploy-rs; it shares the host's Nix store. | No SSH or Nix daemon needed inside. |
| GitLab is our own copy of nixpkgs' packages (`packages/gitlab`), bumped to each release on the day with `make update-gitlab`, and runs in the proxmox container. | nixpkgs lags new minor releases by weeks; we follow every release for CVEs, and never downgrade. |
| GitLab dropped Git over SSH and the registry pull-through caches (`:5000`–`:5003`) in the move. | No SSH logins in 30 days; nothing was configured to use the caches (4 MB). |
| ZFS pool, scrub, disk-error and dataset metrics come from `zpool`/`zfs` via `hardware-telemetry.py`, not node-exporter filesystem metrics. | Debian's node-exporter skips `/mnt`, and a dataset's size excludes its children, so the pool roots read 0% full. |
| Decommissioned, do not recreate: Paperless, OpenArena, Luanti, the Nix builder VM, Coder, Garage/Mimir (zvol `ssd/garage-iscsi`), rpi4 and aarch64 NixOS, Attic, NixOS VMs 101–103 and 106. | Replaced or not worth the upkeep. |
| No `NodeMemoryMajorPagesFaults` alert; `UnitSwapping` (swap-ins per unit) covers memory thrash. | Major faults count first reads of mmapped files too: Immich making thumbnails tripped it with nothing wrong. |
| Loki labels are only `host`, `service` and `container`; `level`, `unit` and `ident` are structured metadata; the line is the app's own output, not wrapped. `service` drops the unit's instance (`sshd@…` → `sshd`, `session-12` → `session`). | Every label value is a stream: per-login and per-connection units made 800+ streams a day. |
| A log line's `level` is the one the app wrote, over journald's priority; known-harmless errors are lowered (never dropped) by a list in `config/vector/journal-remap.vrl`. | Priority only says stdout or stderr. An error should be worth reading: restarts and scanners made thousands a day. |
| Hermes runs as rootless Podman in the NixOS container with `--pid=host`, not Hermes's NixOS module or the Debian host. | The module's Nix packaging is best-effort upstream; keeping it in the container keeps every app in Nix. nspawn's covered `/proc` forces the shared PID namespace; drop it when the host is NixOS. |
| Secrets in logs are redacted twice: Caddy's log filter (`services/caddy.nix`) and Vector's remap (`config/vector/journal-remap.vrl`). | Apps put API keys and tokens in URLs and command lines; Loki has no auth and keeps 62 days. |
| `auditd` runs with `write_logs = no`. | It only drains the kernel's audit queue; journald (and Loki) keep the records. Without it the kernel repeats every record in its own log. |
| Host system accounts live in UID/GID 328–399 (`roles/system`); the container's `messagebus` is pinned to 980. Base groups below 100 still differ (Debian vs NixOS) and are left. | The container shares the host's numbers (`PrivateUsers=no`): the host's `vector` was the container's `immich`. NixOS uses up to 327 and 400–999. Nothing shared depends on a low gid. |
| Memory caps: a unit's peak `memory.current` (page cache included) is 75% of its `MemoryHigh`; `MemoryMax` is 25% above that (2026-12-08). Jellyfin (6G, measured transcodes) and Postgres (6G, unmeasured since its move) are the exceptions. | Room to grow without a 2× buffer everywhere: on proxmox every `MemoryHigh` (~50 GiB) plus the 40 GiB ARC stays under RAM. Re-sized 2026-12-09 from the 24h peak, never below the 7d peak (Immich's thumbnail bursts), floor 16M. Redis keeps 32M for its 16mb `maxmemory`. |
| `machine.slice` (the container) has `MemoryLow=24G`; the ARC keeps 16 GiB free (`zfs_arc_sys_free`). No cap on ZFS's I/O buffers. Scrubs run in daylight only, their queue capped at RAM/80. `hdd/media` and `ssd/immich/encoded-video` write 512K records (were 1M); Tdarr's cache is on `hdd/media`, so a replace is a rename. | Those buffers are kernel memory outside every cgroup and have no size limit: the 1 MiB cache (`zio_buf_comb_1048576`, the 1M-record datasets) peaked at 72 GiB, and Tdarr's nightly reads burst it. With 8 GiB free and a scrub's 4.6 GiB queue on top, the host OOMed (2026-12-13). Protecting the container makes the ARC and the host give way first. |
| No memory-error (EDAC) alerting on the Proxmox host. rasdaemon covers MCE and PCIe AER only; its CXL timeouts at boot are harmless. | The DDR5 is non-ECC: no EDAC driver loads, so memory errors are never reported. Hard crashes show up as BERT records (`ProxmoxHardwareErrorBERT`). |
| API reads of this repo's GitLab project (MRs, review threads, pipelines) use a project access token, `fleet-api-read` (`read_api`, Reporter), from sops `gitlab/api_read_token`: not a personal token. | Read-only and scoped to one project: an agent can read reviews and CI without acting as the operator. GitLab caps lifetimes at 365 days: it expires 2027-12-09 (docs/services/gitlab.md). |
| WriteFreely's Keycloak client (`writefreely`) has no group or `access` flow. | WriteFreely itself refuses any Keycloak user not linked to its one account (registration closed), so a group would guard nothing. |
| Every app that supports Postgres uses the container's shared one; each `fleet/apps/*.nix` must set `database` (`"postgres:<db>"` or why not), and eval checks the database exists. | One backup, restore and monitoring path. Sonarr, Radarr, Prowlarr, Bazarr and ntfy moved off SQLite on 2026-12-14 (pgloader). |
| Each app with a SQLite database has its own `ssd/<app>` dataset bound into the container; the nightly `/var/lib` rsync skips them. | The container's root is ext4 on LVM, outside sanoid. A per-app dataset gets daily snapshots and a per-app rollback. The snapshots are crash-consistent, which SQLite's journal recovers from. |
| wger runs as upstream's image under rootless Podman (with PowerSync), and the shared Postgres has `wal_level = logical`. | nixpkgs has no wger, and packaging it means ~100 Python deps and a JS build. Its phone app (Apple Health import) syncs only through PowerSync, which reads a logical replication slot; `max_slot_wal_keep_size` caps the WAL a dead slot can hold. |
| Mealie signs users in from the edge's `X-Auth-Request-Preferred-Username`; it listens on loopback and compress-proxy drops identity headers not from xcloud-caddy. | One login (oauth2-proxy) instead of two sessions that fall out of step. Every tailnet peer reaches the container's ports, so the header counts only from the edge's tailnet address. |
| Invidious' companion key and Pinchflat's `SECRET_KEY_BASE` are made on the box at first start, not kept in sops. | Neither leaves the container or needs restoring: a new one only ends sessions. nixpkgs' Invidious module already does this for `hmac_key`. |
