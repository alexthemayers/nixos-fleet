# Tdarr (re-encoding)

[Proxmox container](proxmox-container.md), `services/media.nix`. Server :8265
(UI, behind forward-auth `tdarr admin`), node `main` on the iGPU (`av1_qsv`).
Runs 00:00–07:00 only (heat). Libraries `Movies` then `Series` (not `anime`),
queue largest first. Flow, libraries and queue live in Tdarr's database
(`ssd/tdarr`); edit them in the UI or `/api/v2/cruddb`, then update this page.

Flow `Fleet AV1`, per file:
1. **Leave alone:** below 720p (height < 720 and width < 1280), Dolby Vision
   without an HDR10 base, or no video/audio/bitrate.
2. **Skip:** already AV1 ≤ 40 Mbps, Opus 5.1 + stereo (or one stereo), no PGS.
3. **Video:** AV1 at 90% of the source bitrate (max = source, cap 40 Mbps),
   preset `medium`, 2 s keyframes. HDR10/HLG stay 10-bit with their tags and
   mastering data; Dolby Vision becomes HDR10. AV1 already ≤ 40 Mbps is copied.
4. **Audio:** one track, English first, then most channels; dubs and
   commentary go. 5.1+ becomes Opus 5.1 384k + stereo 128k; stereo becomes
   Opus 128k. Opus already in that layout is copied.
5. **Subtitles:** text tracks kept (MP4 `mov_text` becomes SRT), PGS/DVD
   dropped. Metadata stripped; chapters and languages kept.
6. **Checks:** duration within 2%, full health check, smaller than the
   original (else the original stays), owner/mode kept. Then the file is
   replaced in place and Radarr/Sonarr rescan.

Gotchas:
- Originals are gone once replaced: `hdd/media`'s 23:30 snapshot keeps them 7 days.
- Fine film grain is smoothed on grainy 4K Blu-rays at these bitrates; a slower
  preset doesn't help (tested 2026-12-12). Accepted for the space.
- Two encodes saturate the `ssd` pool's writes; ZFS commands crawl meanwhile.
- Cache `/mnt/nfs/media/tdarr-cache`, on `hdd/media` so a replace is a rename (a
  copy from the SSD burst ZFS buffers to 37 GiB). Setgid; files end `tdarr:media`.
