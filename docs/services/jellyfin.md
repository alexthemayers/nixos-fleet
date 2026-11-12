# Jellyfin Service Configuration

Jellyfin is the fleet media server on **`proxmox-applications-debian`**.
Managed config:
[`roles/apps/files/jellyfin`](../../collections/ansible_collections/fleet/debian_guest/roles/apps/files/jellyfin).
Host, port, public URL, and blackbox probe live in
[`fleet/apps/jellyfin.nix`](../../fleet/apps/jellyfin.nix) so Caddy cannot
drift from the guest.

## Overview

GPU-accelerated library and streaming. Public URL
`https://jellyfin.alexmayers.co.za` (edge Caddy → the Debian
guest `:8096`). Server, encoding, network, branding, library options, and
plugin XML are files under `collections/ansible_collections/fleet/debian_guest/roles/apps/files/jellyfin/` overlaid at start. Users,
watch state, and plugin DLLs stay on the config NFS share.

## Networking and Ports

- **Listen**: TCP `8096` on `tailscale0` only (`openFirewall = false`).
- **Published URL**: `JELLYFIN_PublishedServerUrl=https://jellyfin.alexmayers.co.za`.
- **KnownProxies**: `jellyfin-render-config.service` resolves `xcloud-caddy`
  over MagicDNS into `network.xml` at
  `/run/jellyfin/live`, plus `127.0.0.1`. Do not pin Tailscale
  IPv4s in the XML. After a hypervisor reboot that name can lag
  `tailscaled`; `wait-for-host-jellyfin-render-caddy` gates the render unit.
  `ServiceDown` / `EndpointDown` page if it still fails.

## Storage and Mounts

Jellyfin mounts media, configuration, and cache from TrueNAS:

- **NFS Media Mount**: `truenas-scale:/mnt/hdd/media` → `/mnt/nfs/media`
  with `async` and 1 MiB `rsize`/`wsize`.
- **NFS Config Mount**: `truenas-scale:/mnt/ssd/jellyfin/config` →
  `/mnt/nfs/jellyfin/config` **without** `async`.
- **NFS Cache Mount**: `truenas-scale:/mnt/ssd/jellyfin/cache` →
  `/mnt/nfs/jellyfin/cache` with the same `async` / 1 MiB r/w as media.
  `BindPaths` maps it to `/var/cache/jellyfin`. `CachePath` in
  `system.xml` must stay `/var/cache/jellyfin` so it matches the bind.
- **Connectivity Guard**: mounts require `wait-for-host-jellyfin.service`.
  `jellyfin.service` has `RequiresMountsFor` on media, config, and cache.
- **Systemd Overlay**:
  - NFS configuration binds to `/var/lib/jellyfin`.
  - NFS cache binds to `/var/cache/jellyfin`.
  - NFS media binds to `/media`.
  - The Debian guest uses the same three binds. Its package would
    otherwise keep config in `/etc/jellyfin`, so the unit sets
    `--configdir` to `/var/lib/jellyfin/config` and runs as uid 3000,
    which owns that dataset. The cache dataset is chowned to the same
    uid. Do not chown the config dataset.

The XML under `collections/ansible_collections/fleet/debian_guest/roles/apps/files/jellyfin/` is rendered on the guest and bind-mounted
over the NFS copies on every start. A dashboard edit to those files does
not survive the next start.

That split is temporary. Jellyfin config should not live on NFS. A later
change should copy the config onto the host from Ansible, and leave only
the SQLite database, the transcode cache, and the media library on NFS.
Do not make that move as part of the current guest alignment.
  - Declarative XML is copied to `/run/jellyfin/live` then `BindPaths`
    over the NFS dests (**writable** — Jellyfin rewrites `encoding.xml`
    on start).

NFSv4.2 follows MagicDNS: mount `truenas-scale` by name on `tailscale0`
(MTU 1280), not the LAN IP. Do not pin a Tailscale address. The guest
mounts do not set `x-systemd.idle-timeout`. An idle unmount stops
Jellyfin, because the unit requires the mounts and the stop is a clean
exit.

The VM root is a raw file on `truenas-storage`
([vm-roots-lan-nfs](../adr/2026-11-11-vm-roots-lan-nfs.md)).
The cache dataset is a dedicated SSD export (~624 GiB). The config
dataset is still owned as uid **3000** (legacy containers user). Do not
`chown` it to the NixOS `jellyfin` uid; the read-only binds do not need
that.

## Secrets

- **`jellyfin/sso_oid_secret`**: Keycloak client secret for the SSO-Auth
  plugin (`OidClientId` `jellyfin`). Injected via
  `sops.templates."jellyfin-sso-auth.xml"`. Edit with
  `make edit-secrets HOST=proxmox-applications-debian`. Rotate the Keycloak
  client in lockstep.

## Graphics Hardware Acceleration

- **Drivers**: Intel media, OpenCL compute (HDR→SDR), QSV (`vpl-gpu-rt`).
- **Access**: `jellyfin` is in supplementary groups `render` and `video`.
- **encoding.xml**: `HardwareAccelerationType` `qsv`, devices
  `/dev/dri/renderD128`, hardware encode/decode and VPP tonemap on.
- **Memory**: `MemoryHigh` 5G / `MemoryMax` 5G on the Debian guest.
  768M/1536M throttled 4K HDR transcodes before any segment was written.
  3G cgroup-OOM'd HEVC decode on 2026-11-09 and 2026-11-10 (anon ~2.5 GiB).

## Declarative configuration

Source files live next to the module. A switch does not restart
Jellyfin; the overlay is a oneshot into `/run/jellyfin/live`. After
deploy: `systemctl restart jellyfin-render-config.service
jellyfin.service`. Dashboard edits to these files do not survive that
restart.

| Path in repo | Overlay dest |
| --- | --- |
| `config/system.xml` | `/var/lib/jellyfin/config/system.xml` |
| `config/encoding.xml` | `/var/lib/jellyfin/config/encoding.xml` |
| `config/network.xml` | `/run/jellyfin/live/config/network.xml` then bound |
| `config/branding.xml` | `/var/lib/jellyfin/config/branding.xml` |
| `config/database.xml` | `/var/lib/jellyfin/config/database.xml` |
| `config/xbmcmetadata.xml` | `/var/lib/jellyfin/config/xbmcmetadata.xml` |
| `config/logging.json` | `/var/lib/jellyfin/config/logging.json` |
| `plugins/*.xml` | `/var/lib/jellyfin/plugins/configurations/` |
| `libraries/<Name>/` | `/var/lib/jellyfin/root/default/<Name>/` |

Libraries: Anime (`/mnt/nfs/media/anime`), Movies, Documentaries, Music,
Shows (`/mnt/nfs/media/series`). Paths stay the host NFS mountpoints, not
the `/media` bind dest, matching the live library DB.

Movies and Shows are encoded to AV1 by Tdarr
([media-automation.md](media-automation.md)). Until a title is
replaced, Jellyfin plays the file on disk.

## Metadata

Identification is the sidecar NFO next to the file, not `library.db`.
See [jellyfin-metadata.md](../runbooks/jellyfin-metadata.md).

- **Movies / Shows / Documentaries**: TMDB, then OMDb. AniDB is off.
- **Anime**: AniDB first, then TMDB.
- **Save**: `SaveLocalMetadata` and the Nfo saver are on. Movies and
  Shows NFO are written by Radarr/Sonarr
  ([2026-09-11-arr-writes-nfo-and-refreshes-jellyfin](../adr/2026-09-11-arr-writes-nfo-and-refreshes-jellyfin.md)).
  Anime and Documentaries still get a dashboard Identify write.
- **Embedded titles**: off on every video library. Scene-release MKV
  tags must not beat the NFO.
- **Country / language**: `en` / `US` for matching (`system.xml` and
  the video libraries). Do not use `ZA` as TMDB's release picker.
- **Ingest (Movies / Shows)**: Radarr and Sonarr own grabs, renames,
  upgrades, and NFO. Connect refreshes this server. Bazarr writes
  `.srt`
  ([media-automation.md](media-automation.md),
  [2026-09-09-arr-stack-acquisition](../adr/2026-09-09-arr-stack-acquisition.md)).
- **Ingest (Anime / Documentaries)**: one title per folder; series as
  `Show/Season 01/…`. Manual sidecar flow
  ([jellyfin-metadata.md](../runbooks/jellyfin-metadata.md)).
- **Refresh**: Identify the item, confirm the NFO `tmdbid`, lock it.
  Do not "Replace all metadata" on a library.
- **Audit**: `make jellyfin-library-audit` SSHes to `proxmox-applications-debian` and reports
  missing sidecars, multi-movie folders, nested season packs, rarsets,
  and AppleDouble `._*`
  ([jellyfin-metadata.md](../runbooks/jellyfin-metadata.md)).

**Not** in git: `jellyfin.db` / `library.db` (users `alex`,
`alex.mayers`, `callum.mcdonald`, `tim.mayers`, `nica`; watch progress),
metadata, trickplay, and plugin DLLs (SSO-Auth 4.0.0.4, AniDB 11.0.0.0).
`system.xml` still lists the SSO-Auth plugin repository so the dashboard
can update those DLLs.

SSO branding posts to `/sso/OID/start/keycloak`. Keycloak grants access
([2026-09-04-jellyfin-sso-groups](../adr/2026-09-04-jellyfin-sso-groups.md)):

| Keycloak | Jellyfin |
| --- | --- |
| `jellyfin:read` (default realm role) | All libraries, not admin |
| group `jellyfin admin` | Administrator, all libraries |

Every Keycloak user has `jellyfin:read`. Put a user in `jellyfin admin`
only if they need the dashboard. Do not use realm role `admin` for
Jellyfin. SSO-Auth `RoleClaim` is `roles`. Local password users (`alex`,
`tim.mayers`) are unchanged. CanonicalLinks in `SSO-Auth.xml` map
Keycloak usernames onto existing Jellyfin GUIDs (`alex.mayers`,
`callum.mcdonald`, `nica`). Do not regenerate those GUIDs. The
container mount is read-write so a first SSO login can append a link.
`make deploy-debian-guest` copies new links into this file and pushes
every other SSO setting from the repo. Commit that checkout diff. The
client secret stays `@OID_SECRET@`
([2026-11-12-jellyfin-sso-canonical-links](../adr/2026-11-12-jellyfin-sso-canonical-links.md)).

- **JSON logging**: Serilog console JSON for Loki (same template as
  before).
- **Stop timeout**: `TimeoutStopSec = "15s"`.
- **Restart**: `on-failure`, `10s`.
- **Transcode throttling**: `EnableThrottling` true, delay 180s, keep
  720s. See
  [2026-08-31-jellyfin-transcode-throttle](../adr/2026-08-31-jellyfin-transcode-throttle.md)
  and
  [2026-09-04-jellyfin-declarative-config](../adr/2026-09-04-jellyfin-declarative-config.md).

Do not set nixpkgs `services.jellyfin.forceEncodingConfig`; its generated
XML is a subset of this host's `encoding.xml`.

## Alerting

`ServiceDown` on `jellyfin-render-config.service` and `EndpointDown` on
`https://jellyfin.alexmayers.co.za/web/`. GPU hangs:
`IntelGPUDriverHang` (`fleet-hardware`).

## I/O benchmark

The Go bench in
[`scripts/jellyfin-io-bench`](../../scripts/jellyfin-io-bench) probes the
NFS cache mount, runs 4K QSV HLS onto that dataset (unthrottled and
`ffmpeg -re`) plus a tmpfs control, and benches **Direct Play** of a 4K
remux clip (default: Oppenheimer UHD). Direct Play drops the page cache,
then:

- fills a 10 s virtual player buffer draining at 128 Mbps (UHD Blu-ray
  max — this file averages ~65 Mbps)
- sequential-reads the same clip uncapped
- demuxes 120 s of the remux with jellyfin-ffmpeg (`-c copy`, then `-re`)

A stall is a buffer underrun or `ffmpeg -re` speed below 0.90 for 1.5 s.
The bench records guest iowait, NFS byte/RPC counters, dest space, and
HTTP availability of `http://127.0.0.1:8096` during transcode load.

It must run **on `proxmox-applications-debian`**. Build the `x86_64-linux`
binary on `proxmox-dev` (path flake after rsync), not on the laptop:

```bash
make bench-jellyfin-io
# or: ./scripts/run-jellyfin-io-bench.sh
# DURATION=90s HOST=proxmox-applications-debian ./scripts/run-jellyfin-io-bench.sh probe
# ./scripts/run-jellyfin-io-bench.sh directplay
```

Subcommands: `dns`, `probe` (mount, export, uid write, Jellyfin HTTP,
automount), `transcode` (idle, NFS unthrottled, NFS throttled, tmpfs
throttled), `directplay` (player buffer + sequential + ffmpeg copy),
`all`. JSON goes to `/root/jellyfin-io-bench.json` on the Jellyfin host.
The runner copies the binary to `/root/jellyfin-io-bench.bin`. The flake
attr is `.#packages.x86_64-linux.jellyfin-io-bench`.
