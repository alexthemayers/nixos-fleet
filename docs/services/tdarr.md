# Tdarr (re-encoding)

[Proxmox container](proxmox-container.md), `services/media.nix`: server :8265
(UI, forward-auth `tdarr admin`), node `main` on the iGPU, around the clock.
Library `Movies` only (`Series` off), largest first; pause by turning its
processing off. Flow and queue live in Tdarr's DB (`ssd/tdarr`; UI or `cruddb`).

Flow `Fleet AV1 v2`, per film (two Custom JS steps, the rest community plugins):
1. **Leave alone:** below 720p, DV profile 5, no video or audio, or `FLEET_ENCODE=2` (done).
2. **Video plan:** nine 10 s samples, `av1_qsv` ICQ 16–24: the highest level
   under 90% of the source's size where every sample scores VMAF (4K model at
   4K) mean ≥ 98.5 and 5th percentile ≥ 97. Else, or with HDR10+ (`av1_qsv`
   drops it), the video stays; AV1 ≤ 40 Mbps is copied. The file's `FLEET_VIDEO`
   tag records why (`av1-q20-74pct`, `source-nomatch`, `source-hdr10plus`).
3. **Cap:** over 41 Mbps, one re-encode from the original at VBR 38 (max 40).
4. **Audio:** one track, English first, no commentary, most channels: Opus 7.1
   512k or 5.1 384k plus stereo 128k at −3 dB (the downmix clips), or stereo
   128k alone; never above the source's bitrate. AC3/EAC3 decode with DRC off.
   A lossy track the TV plays (AAC, AC3, EAC3, Opus) that Opus can't undercut is copied.
5. **Subtitles:** text kept (`mov_text` becomes SRT); PGS/DVD and unreadable dropped.
6. **Checks:** duration within 2%, health check, cap, audio, smaller than the
   original (else it stays). Then replaced in place and Radarr rescans.

Gotchas:
- Replaced originals survive only in a 23:30 `hdd/media` snapshot (7 days).
- `av1_qsv` writes MaxCLL 1 nit when the source's is unknown (0): the plan
  deletes that record first. Every encoder option needs `:v` or libopus gets it.
- VMAF pairs frames by number (`setpts=N`; MKV's 1 ms timestamps mispair) and
  scores every 5th: `av1_qsv`'s layered P frames flatter every 2nd or 4th.
- Cache `/mnt/nfs/media/tdarr-cache`, on `hdd/media` so a replace is a rename.
