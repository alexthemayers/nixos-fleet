# Tdarr (re-encoding)

[Proxmox container](proxmox-container.md), `services/media.nix`: server :8265
(UI, forward-auth `tdarr admin`), node `main` on the iGPU, around the clock.
Libraries `Movies` and `Series` run flow `Fleet media v3`; pause one by turning
its processing off. Queue and settings live in Tdarr's DB (`ssd/tdarr`).

The flow is `services/tdarr/` (`flow.py`, `plan.js`, `inject-hdr.js`): `tdarr-flow`
writes it into Tdarr's DB on deploy, so edits in Tdarr's UI are lost.

Per file:
1. **Leave alone:** below 720p, no video or audio, `FLEET_ENCODE=3` (done), or nothing to change.
2. **Audio:** original language default, plus English (no original in `movie.nfo`: films English first);
   per language the track with most channels. AAC/AC3/E-AC3/MP3/Opus copied; TrueHD, DTS, FLAC,
   PCM become AAC 5.1 640k (128k a channel below 6). No DRC, no gain, no stereo track.
3. **Subtitles:** text and PGS kept (`mov_text` becomes SRT); DVD, DVB and unreadable dropped.
4. **Video budget**, overall: film 40 Mbps at 4K, 20 at 1080p, 10 below; episodes half.
   Within it the video is copied (`FLEET_VIDEO=source`). Over it: HEVC Main10 (`hevc_qsv`
   VBR, look-ahead) at 95% of the budget less audio and subtitles; `inject-hdr.js` puts back
   HDR10+ and Dolby Vision (profile 7 becomes 8.1; a dual-track remux's enhancement-layer track
   counts and goes, its RPU kept). Other extra video tracks go. DV 5, or HDR10+/DV outside HEVC,
   over budget: left alone. `FLEET_VIDEO` says what happened (`hevc-dv-hdr10plus`).
5. **Checks:** duration within 2%, health check (VAAPI decode), within budget, audio, 1–110% of
   the original's size (a remux writes mkvmerge's zlib PGS raw). Replaced in place; the arr rescans.

Gotchas:
- Replaced originals survive only in a 23:30 `hdd/media` snapshot (7 days).
- Cache `/mnt/nfs/media/tdarr-cache`, on `hdd/media` so a replace is a rename.
- A container deploy kills running jobs; Tdarr restarts them from scratch.
- Jellyfin's NFO saver rewrites `movie.nfo` without `<originallanguage>` (83 of 228 kept it, 2026-12-16).
