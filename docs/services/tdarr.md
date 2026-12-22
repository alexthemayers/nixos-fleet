# Tdarr (re-encoding)

[Proxmox container](proxmox-container.md), `services/media.nix`: server :8265
(UI, forward-auth `tdarr admin`), node `main` on the iGPU, around the clock.
Libraries `Movies`, `Series`, `Anime` and `Documentaries` (Sonarr's three roots) run flow
`Fleet media v3`; pause one by turning its processing off. Queue and settings live in Tdarr's DB (`ssd/tdarr`).

The flow is `services/tdarr/` (`flow.py`, `plan.js`, `inject-hdr.js`, `health-check.js`): `tdarr-flow`
writes it into Tdarr's DB on deploy, so edits in Tdarr's UI are lost; a deploy restarts running jobs.

Per file:
1. **Leave alone:** below 720p, no video or audio, `FLEET_ENCODE=3` (done), nothing to change, or only
   flags: `mkvpropedit` sets those in place (no rewrite, so no second copy in the day's snapshot).
2. **Audio:** original language default (the arr's, by API; its `config.xml` a credential), plus English;
   none known: English first. Neither in the file: the plan fails (wrong release, TdarrErrors).
   Per language the track with most channels. AAC/AC3/E-AC3/MP3/Opus copied; TrueHD, DTS, FLAC,
   PCM become AAC 5.1 640k (128k a channel below 6). No DRC, no gain, no stereo track.
3. **Subtitles:** text and PGS kept (`mov_text` becomes SRT); DVD, DVB, unreadable dropped. None default
   (the TV app burns PGS in, as SDR); forced only in the default audio's language, text over PGS; SDH kept.
4. **Video budget**, overall: film 40 Mbps at 4K, 20 at 1080p, 10 below; episodes half. Up to 15% over,
   the video is copied (`FLEET_VIDEO=source`); beyond, HEVC Main10 (`hevc_qsv` VBR, look-ahead) at 95% of
   the budget less audio and subtitles; `inject-hdr.js` puts back HDR10+ and Dolby Vision (profile 7 becomes
   8.1; a dual-track remux's enhancement-layer track counts and goes, its RPU kept). Other extra video tracks
   go. DV 5, or HDR10+/DV outside HEVC, over budget: left alone. `FLEET_VIDEO` says what happened.
5. **Checks:** duration within 2%, health check (VAAPI decode), within budget +15%, audio, 1–110% of
   the original's size (a remux writes mkvmerge's zlib PGS raw). Replaced in place; the arr rescans.

Gotchas:
- Cache `/mnt/nfs/media/tdarr-cache` is on `hdd/media` (a replace is a rename); originals live on 7 days in its snapshot.
- Only Jellyfin writes `<originallanguage>` in an NFO; an arr's rewrite (every import) drops it until Jellyfin's next.
