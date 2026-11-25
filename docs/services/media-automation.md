# Media automation (Radarr / Sonarr / Prowlarr / qBittorrent / FlareSolverr / Bazarr)

Acquisition, rename, quality upgrades, NFO, and text subtitles for
Jellyfin **Movies** and **Shows**. Live config:
[`fleet.debian_guest` apps](../../collections/ansible_collections/fleet/debian_guest/roles/apps/tasks/)
(`radarr.yml`, `sonarr.yml`, …). The Nix
`services/media-automation` tree was deleted with the Debian cutover.
Decisions:
[2026-09-09-arr-stack-acquisition](../adr/2026-09-09-arr-stack-acquisition.md),
[2026-09-11-arr-writes-nfo-and-refreshes-jellyfin](../adr/2026-09-11-arr-writes-nfo-and-refreshes-jellyfin.md),
[2026-09-11-bazarr-external-subs](../adr/2026-09-11-bazarr-external-subs.md).
Pairing and library import:
[media-automation.md](../runbooks/media-automation.md).

Runs on **`proxmox-applications-debian`** only, next to Jellyfin and
`/mnt/nfs/media`.

## Networking

Tailnet only. No Caddy vhost yet (no DNS). `openFirewall = false`; ports
are open on `tailscale0` only.

| UI | URL |
|---|---|
| Radarr | `http://proxmox-applications-debian:7878` |
| Tdarr | `http://proxmox-applications-debian:8265` |
| Sonarr | `http://proxmox-applications-debian:8989` |
| Prowlarr | `http://proxmox-applications-debian:9696` |
| qBittorrent | `http://proxmox-applications-debian:8081` |
| FlareSolverr | `http://proxmox-applications-debian:8191` |
| Bazarr | `http://proxmox-applications-debian:6767` |

A later public vhost would be per-vhost oauth2-proxy on `xcloud-caddy`,
not fleet-wide forward-auth
([2026-08-29-oauth2-proxy-coverage](../adr/2026-08-29-oauth2-proxy-coverage.md)).

## Storage

qBittorrent saves under `/mnt/nfs/media/downloads` on the same NFS
dataset as `movies/` and `series/` so Radarr/Sonarr import is a
hardlink. Anime and documentaries are not root folders.

Sonarr `-data` is `/mnt/nfs/media/arr-stack/sonarr/.config/NzbDrone`.
Radarr `-data` is `/mnt/nfs/media/arr-stack/radarr/.config/Radarr`.
Prowlarr, Bazarr, and qBittorrent use
`/mnt/nfs/media/arr-stack/{prowlarr,bazarr,qbittorrent}`. The Sonarr
and Radarr sqlite files are in those `.config` directories. Pointing
`-data` at the parent creates a new empty database and a fresh
`config.xml` beside them. **Not** in git: API keys, indexer
credentials, download-client pairing, the WebUI password, subtitle
provider logins.

Prowlarr full-syncs indexers to Radarr and Sonarr on `127.0.0.1`.
qBittorrent is the download client on all three (categories
`radarr` / `sonarr` / `prowlarr`). Same-host `*arr` calls skip
WebUI auth (`WebUI\LocalHostAuth=false`); the tailnet UI still
needs the password. Roots are `/mnt/nfs/media/movies` and
`/mnt/nfs/media/series` only.

## Quality

Both apps use the **Ultra-HD** profile with upgrades on. Live only
(not in Nix):

| | Movies (Radarr) | Series (Sonarr) |
|---|---|---|
| Cutoff | WEB 2160p | WEB 2160p |
| Allowed above 1080p | WEB 2160p, Bluray-2160p | WEB 2160p, Bluray-2160p |
| Remux | off | off |

Quality definitions (MB/min): 1080p WEB max 15; 4K WEB max 40;
Bluray-2160p max 60. HDTV-2160p (often upscales) stays off.
Anime and documentaries stay off *arr.

Remux stays **off** in that live profile. The library encode is separate
from what Radarr grabs
([2026-11-10-av1-opus-encode](../adr/2026-11-10-av1-opus-encode.md)):

| | Target |
|---|---|
| Video | AV1. QSV VBR: average 36 Mbps, ceiling 40 Mbps. A source under 40 Mbps uses 90% of its own bitrate as the average and that bitrate as the ceiling. AV1 that is already the right depth and at or under 40 Mbps is copied. HEVC is encoded |
| Audio | Opus 5.1 at 384 kbps and Opus stereo at 128 kbps when the source has surround; one Opus stereo track at 128 kbps otherwise. Other audio tracks are dropped |
| Subtitles | Text streams and chapters copied. PGS and VobSub dropped. Bazarr still writes `.srt` |
| Name | The release name stays. Tdarr replaces the file at the same path |
| Tags | Source `BPS`, `NUMBER_OF_BYTES`, and `NUMBER_OF_FRAMES` are dropped. The container size and duration are the bitrate |

A file already in that shape is left alone, including one Radarr still
calls Remux. Anything else (HEVC, video above 40 Mbps, or the wrong
audio) is an encode candidate. A missing stream bitrate is
`size * 8 / duration` minus known audio bitrates. If size or duration
is missing too, the file is left in place.

## Tdarr

Tdarr on `proxmox-applications-debian` runs the encode. Pause and
worker counts are whatever the UI stored
([2026-11-10-tdarr-follows-the-ui](../adr/2026-11-10-tdarr-follows-the-ui.md)).
The web UI is `http://proxmox-applications-debian:8265`. The internal
node is `fleet-apps`. Git does not create a library and does not write
`pauseAllNodes` or the worker limits.

Movies uses the `fleet-av1` Flow
([2026-11-10-tdarr-av1-flow](../adr/2026-11-10-tdarr-av1-flow.md)):
Community plugins for backup, checks, replace, and *arr notify, plus
fleet classify and encode Custom JS for the AV1 plan. A file that
passes the checks replaces the source in place (`replaceOriginalFile`)
and clears the job directory on the node; there is no review hold.
Encode does not use Begin Command / Execute. The image node run script
is replaced: `s6-setuidgid abc` drops the host `render` group that
`--group-add=keep-groups` put on the supervisor, and with `PUID=0`
that setuid does not change the user. A host `ExecStartPost` copies
the node tree onto NFS `/temp/node-home` (once per image id) and binds
it over `/app/Tdarr_Node` so `./tdarr-workDir2-<job>` lands on the SSD
share, not the guest root overlay. The run script waits until
`/proc/self/mountinfo` shows that bind (not a durable NFS file marker).
Successful encodes run `replaceOriginalFile` (source on
`/mnt/nfs/media` is replaced; the job directory is removed from the
node). `NODE_OPTIONS` loads a
require patch so customFunction reads `script.js` from the worker
directory. The hook loads in every Node process in the container and
only rewrites that one require id. The run script and the patch are
`tdarr:media` (uid 3007, gid 3000) on the flow directory, the same
place as the other files this unit bind-mounts. A file mounted over
the plugin tree is read-only to plugin sync, and the flow plugins
then never arrive. A failed `av1_qsv` check throws. An unconnected
output is Tdarr's not-required verdict
and retires the file. A deploy copies the flow artefacts, upserts the
flow over the live API (injecting Radarr/Sonarr `ApiKey` from their
`config.xml`), attaches it to Movies with library cache `/temp`, and
removes `Tdarr_Plugin_fleet_hevc`. It does not clear the pause. A
changed node run script, require patch, or workdir bind helper
restarts the unit. Backup runs
only on the encode path under
`/mnt/nfs/media/arr-stack/tdarr/backup/` with relative paths. Shows
is not attached. A restart with the worker env unset zeroes the worker
counts; set them again in the UI afterwards. Do not run that job while
Jellyfin is transcoding: the guest is 12 GiB, Jellyfin's cap is 5 GiB,
and Tdarr's cap is 3 GiB ([memory.md](../memory.md)). Bazarr still
writes `.srt`.

## Jellyfin and sidecars

Live only (not in Nix). Radarr and Sonarr Connect (`Emby / Jellyfin`)
point at `127.0.0.1:8096` and update the library on import, upgrade,
rename, and delete. Kodi/XBMC metadata is on: Radarr writes
`movie.nfo` plus poster/fanart; Sonarr writes `tvshow.nfo`, episode
`.nfo`, and artwork. Bazarr writes `.srt` next to Movies/Shows files
and ignores PGS when deciding whether a title already has subs. It
also talks to local Jellyfin so a new subtitle refreshes the library.
Extra files `srt,nfo` stay imported. Anime and documentaries are not
Bazarr roots.

## No VPN

qBittorrent peer traffic leaves this VM's WAN path. There is no
gluetun or WireGuard killswitch
([2026-09-09-arr-stack-acquisition](../adr/2026-09-09-arr-stack-acquisition.md)).
A home-router inbound forward of the torrenting port is outside this
repo and only affects swarm connectivity.

Listen/DHT is UDP `41666`. libtorrent uses the OS default socket
buffer (212 KiB) unless `net.core.rmem_default` is raised. On this host
that default is 4 MiB so DHT/uTP does not overflow and fire
`TailscaleNodeUDPBufferErrors`. Do not lower it without checking
`ss -uamp` drops (`skmem d…`) on the qBittorrent sockets.

## Memory

`MemoryMax` 1G on Radarr, Sonarr, and qBittorrent; 768M on Prowlarr;
512M on Bazarr; 2G on FlareSolverr (Chromium). Listed in
[memory.md](../memory.md). Check live RSS before raising again.

## Alerting

`ServiceDown` / `ServiceCrashLooping` cover the *arr units. Blackbox
job `blackbox_http_internal` probes the tailnet UIs (including Tdarr
`:8265`); `EndpointDown` uses `probe_success`. `TdarrServiceNotActive`
pages when `tdarr.service` is not active for 5 minutes (failed *or*
stuck inactive/activating). `AppsGuestRootDiskHigh` warns when the
apps guest `/` has under 35% free for 15 minutes (earlier than the
fleet-wide 5% `NodeFilesystemAlmostOutOfSpace`).
`TailscaleNodeUDPBufferErrors` is qBittorrent DHT on this host, not
Tailscale itself. Dashboard: Grafana folder `fleet`,
`fleet-media-automation` (unit state including Tdarr / qBittorrent,
root disk used %, UDP buffer drops). Queue depth and failed grabs need
an exporter (`exportarr`) this flake does not package.

## Out of scope

Lidarr, music. Anime and documentaries stay on
[jellyfin-metadata.md](../runbooks/jellyfin-metadata.md).
