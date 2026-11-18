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

Leave the node paused (or hold the queue) until the pilot matrix looks
right. Movies uses the `fleet-av1` Flow. A successful check path
replaces the source in place; there is no Require Review hold. Do not
clear the pause for a full library pass before the pilot matrix looks
right.

A restart drops an in-flight job and, because the unit does not export
worker counts, zeroes them. After a restart, set the counts again in
the UI.

1. Pause the node at `http://proxmox-applications-debian:8265` before
   a deploy or a restart.
2. Deploy the `tdarr` tag (`--tags tdarr`). The role upserts
   `fleet-av1`, attaches it to Movies, and removes the classic local
   plugin. It does not clear the pause.
3. Confirm Movies `flowId` is `fleet-av1`, `pluginIDs` is empty,
   library `cache` is `/temp`, and
   `/mnt/nfs/media/arr-stack/tdarr/backup/` exists. A changed node run
   script, require patch, or workdir bind helper restarts Tdarr and
   zeroes the worker counts; set them again in the UI. Confirm
   `Tdarr_Node` still has the host `render` group
   (`grep Groups /proc/$(pidof Tdarr_Node)/status` includes `991`),
   `findmnt /app/Tdarr_Node` (inside the container) shows the NFS
   bind of `tdarr-temp/node-home`, and new `tdarr-workDir2-*` dirs
   appear there (not under the Podman overlay on `/`). After a
   successful encode, the source under `/mnt/nfs/media` is replaced
   and the job directory is gone from `node-home`. Confirm the same
   after a second `systemctl restart tdarr` (the node waits on
   mountinfo, not a durable NFS file marker; ExecStop unbinds before
   podman stop so the restart does not burn TimeoutStopSec). Stale overlay
   `tdarr-workDir2-*` under the Podman storage fill the guest root;
   remove them only after a stop if `df -h /` is full. `AppsGuestRootDiskHigh`
   warns before the guest hits the fleet-wide 5% floor.
4. Files already marked Not required by the old dead-end encoder
   check stay that way. On the guest, dry-run then apply once:

   ```bash
   python3 /mnt/nfs/media/arr-stack/tdarr/flow/requeue_gpu_false_skips.py
   python3 /mnt/nfs/media/arr-stack/tdarr/flow/requeue_gpu_false_skips.py --apply
   ```

   That queues only a file whose newest transcode report died on
   `Encoder av1_qsv is disabled` and `No next plugin`.

   After the workdir-bind / ENOSPC fix, files stuck on
   **Transcode error** can be queued the same way (dry-run first):

   ```bash
   python3 /mnt/nfs/media/arr-stack/tdarr/flow/requeue_transcode_errors.py
   python3 /mnt/nfs/media/arr-stack/tdarr/flow/requeue_transcode_errors.py --apply
   ```

   Size-gate rejects and broken remuxes will fail again when they
   run; that is expected.
5. Pilot outside the library (temp or backup only): 8-bit SDR, HDR10,
   10-bit SDR, DV profile 5 (must refuse), DV 8.1, stereo-only,
   non-English. Probe AV1, transfer, Opus pair or stereo, language
   tags. `ffmpeg -encoders` listing `av1_qsv` is not that check.
6. Run one Movies title end-to-end and confirm the source is replaced
   and Radarr refreshes. Unpause when ready for a wider pass. Close
   #19 only when a deliberate failed check has left the original and
   its backup.

Do not run a Tdarr job while Jellyfin is transcoding on this guest.

## Do not

- Point Sonarr or Bazarr at `/mnt/nfs/media/anime` or
  `/mnt/nfs/media/documentaries`.
- "Replace all metadata" in Jellyfin after a rename.
- Put `serverConfig` for qBittorrent in Nix (it would overwrite the
  WebUI password and `LocalHostAuth` bypass on every switch).
- `chown` `/mnt/nfs/jellyfin/config` or the media dataset to a guessed
  uid. If import cannot write, test as the service user
  first; the export may squash to uid 3000.
