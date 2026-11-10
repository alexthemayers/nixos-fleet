# Runbook: Radarr / Sonarr pairing and library import

Movies and Shows acquisition lives on `proxmox-applications-debian`
([2026-09-09-arr-stack-acquisition](../adr/2026-09-09-arr-stack-acquisition.md)).
Do not add Anime or Documentaries as Sonarr root folders.

## After switch

1. Confirm the units are up:

   ```bash
   ssh root@proxmox-applications-debian \
     systemctl is-active radarr sonarr prowlarr qbittorrent flaresolverr bazarr
   ```

2. qBittorrent first-run password is in the journal, not in git.
   The live WebUI password stays in
   `/var/lib/qBittorrent/.../qBittorrent.conf`. Tailnet login still
   needs it. `*arr` on the same VM talk to `127.0.0.1:8081` with
   `WebUI\LocalHostAuth=false` (localhost only). Do not put
   `serverConfig` in Nix or a switch will wipe both the password and
   that bypass. Default Save Path is
   `/mnt/nfs/media/downloads`.

3. Prowlarr (`:9696`) already has FlareSolverr
   (`http://127.0.0.1:8191/`, timeout 90s, tag `cloudflare`) and
   full-sync apps for Radarr (`127.0.0.1:7878`) and Sonarr
   (`127.0.0.1:8989`). On each new Cloudflare indexer set the
   `cloudflare` tag / Indexer Proxy **before** Test. A Test with the
   proxy left at None hits the site directly and still reports
   `blocked by CloudFlare Protection`. Then Settings → Apps →
   Sync App Indexers.

4. qBittorrent is already the download client on Prowlarr, Radarr,
   and Sonarr (`127.0.0.1:8081`, categories `prowlarr` / `radarr` /
   `sonarr`). Completed-download handling and hardlinks are on.
   Roots are `/mnt/nfs/media/movies` and `/mnt/nfs/media/series`.
   Rename is on for new grabs. Do not add anime or documentary
   roots.

5. Radarr and Sonarr Connect already have `Jellyfin` at
   `127.0.0.1:8096` (library update on import / upgrade / rename /
   delete). Kodi/XBMC metadata is on and writes `movie.nfo` /
   `tvshow.nfo`. Settings → Connect → Test if a refresh stops
   landing.

6. Bazarr (`:6767`) is paired to Radarr and Sonarr on `127.0.0.1`,
   and to Jellyfin at `127.0.0.1:8096` so a new `.srt` refreshes
   the library. It ignores PGS when deciding a title already has
   subs. The default language profile is English. Add a subtitle
   provider in the UI (OpenSubtitles.com or similar); until then it
   will sync and find nothing. After a provider exists, run a wanted
   search from the Movies/Series views. Do not point it at anime or
   documentaries.

## Import existing Movies

Radarr matches by folder and file name, not the sidecar `tmdbid`.
Most folders are scene-named. Do not bulk-accept.

1. Root folder `/mnt/nfs/media/movies` is already there. Movies →
   Library Import. Confirm every low-confidence match.
2. Rename in small batches, not one mass action.
3. After each batch:

   ```bash
   make jellyfin-library-audit
   ```

   Spot-check those titles in Jellyfin. Watch progress and trickplay
   on renamed paths may reset. That is accepted.

## Import existing Shows

Same care against `/mnt/nfs/media/series` (root already added).
Confirm season/episode mapping before rename batches. Same audit
and Jellyfin spot-check.

## Tdarr

Tdarr is installed and paused
([2026-11-10-tdarr-hevc-paused](../adr/2026-11-10-tdarr-hevc-paused.md)).
Do not add a library or clear `pauseAllNodes` as part of a deploy.
A one-file test is the UI at
`http://proxmox-applications-debian:8265`: one library, plugin
`Tdarr_Plugin_fleet_hevc`, one GPU worker, then clear the pause.
Leave that paused while `media-optimize` is running.

## Pilot one HEVC encode

The live profile still has Remux off. Do not turn it on, and do not
set `MEDIA_OPTIMIZE_AUTO=1`, until a full replace of one title looks
right in Litefin or Jellyfin iOS.

1. Decision only (no encode). The script exits 10 when the file needs
   an encode (`make` reports `Error 10`):

   ```bash
   make media-optimize CHECK=1 \
     FILE='/mnt/nfs/media/movies/The Odyssey (2026)/The Odyssey (2026) Remux-2160p.mkv'
   ```

   A clip that never replaces the Remux:

   ```bash
   make media-optimize SECONDS=20 \
     FILE='/mnt/nfs/media/movies/The Odyssey (2026)/The Odyssey (2026) Remux-2160p.mkv'
   ```

   `DRY_RUN=1` encodes the whole file into
   `/mnt/nfs/jellyfin/cache/optimize-work/` and leaves the source.

2. Check the clip: HEVC Main 10, E-AC3 plus AAC, no PGS, average at or
   under 60 Mbps. Play it.

3. Run the same `make media-optimize` **without** `SECONDS` or
   `DRY_RUN` to verify and replace that one file. The new file keeps
   the source owner and mode. Sidecars that share the old basename
   (`.srt`, per-file `.nfo`) are renamed with it. `movie.nfo` stays.
   Refresh the title in Radarr or Sonarr afterwards. The download
   hardlink, if any, keeps seeding. A Dolby Vision file with no HDR10
   base is left in place.

A deploy of the Tdarr role sets `pauseAllNodes` again when it is off.
That restart stops an in-flight Tdarr job. An already-paused Tdarr is
not restarted.

`scripts/media-optimize-enqueue.sh` only encodes when
`MEDIA_OPTIMIZE_AUTO=1`. A finished fleet encode is not queued again.

## Do not

- Point Sonarr or Bazarr at `/mnt/nfs/media/anime` or
  `/mnt/nfs/media/documentaries`.
- "Replace all metadata" in Jellyfin after a rename.
- Put `serverConfig` for qBittorrent in Nix (it would overwrite the
  WebUI password and `LocalHostAuth` bypass on every switch).
- `chown` `/mnt/nfs/jellyfin/config` or the media dataset to a guessed
  uid. If import cannot write, test as the service user
  first; the export may squash to uid 3000.
