---
status: superseded by [2026-11-10-av1-opus-encode.md](2026-11-10-av1-opus-encode.md)
date: 2026-11-10
---

# Grab a Remux, then replace it with a fleet HEVC encode

## Context and Problem Statement

Radarr and Sonarr can grab a UHD Remux. Players such as Litefin, Jellyfin
iOS, and browsers cannot Direct Play that file: DTS-HD/TrueHD and
60–80 Mbps HEVC force a remux or a full HDR tonemap. How should Movies
and Shows be stored so the library is one format the apps host iGPU can
decode and, when needed, transcode?

## Decision Drivers

* Keep the highest-quality source as the encode input.
* One library file afterwards. The Remux is deleted only after verify.
* Target: HEVC, HDR10 or HLG preserved (Dolby Vision becomes HDR10),
  video at or under 60 Mbps, E-AC3 5.1 plus AAC stereo when the source
  has surround, AAC stereo only otherwise.
* Drop PGS/VobSub. Text subtitles stay with Bazarr.
* Do not re-queue a file that already matches that format, even if
  Radarr still labels it Remux.
* Prove the settings on one file before any automatic enqueue.

## Considered Options

* Leave quality profiles as they are and transcode on every play
* Tdarr on `proxmox-applications-debian`
* A fleet script using jellyfin-ffmpeg QSV on the apps iGPU

## Decision Outcome

Chosen option: "A fleet script using jellyfin-ffmpeg QSV on the apps
iGPU", because the pilot is one command, the verify-then-unlink rules
stay in git, and Tdarr can wait until those settings are accepted.

`scripts/media-optimize-encode.sh` re-encodes with `hevc_qsv` in VBR
(average 54 Mbps, ceiling 60 Mbps) when the source video is above
60 Mbps. A source below that ceiling uses 90% of its own bitrate as
the average and that bitrate as the ceiling, so the encode stays VBR
and does not grow past the source. QVBR (`global_quality`) is not
used: quality 22 spent about 9 Mbps on a 64 Mbps Remux. HEVC that is
already the right bit depth and at or under 60 Mbps is copied; only
audio and PGS change. A missing stream bitrate is calculated from
file size and duration. If those are missing too, the source is left
in place. The encode passes `-map_metadata -1` for the file and for
each stream, so mkvmerge's `BPS`, `NUMBER_OF_BYTES`, and
`NUMBER_OF_FRAMES` tags are not copied. ffmpeg does not write
replacements. Players then use the container size and duration.
Chapters are kept. HDR mastering stays in the bitstream. Work files live on
`truenas-scale:/mnt/ssd/jellyfin/cache` (`optimize-work/`). A failed
encode is kept under `optimize-work/failed/` (at most two files, or
100 GiB) and the source is left untouched. The library file is
unlinked, not overwritten, so a qBittorrent hardlink keeps seeding.

The output name keeps the source quality token (`Remux-2160p`,
`Bluray-1080p`, …) and adds `FleetHDR`, so Radarr/Sonarr still see the
file at the quality cutoff. The upgrade guard is the file itself
(HEVC, the audio pair, bitrate), not the name. A finished encode is
not queued again.

Automatic enqueue stays off. `MEDIA_OPTIMIZE_AUTO=1` is the switch.
The first real replace is one title, run by hand.

### Consequences

* Good, because Litefin/iOS/browsers get a capped HEVC file instead of
  a UHD Remux, and a later play only transcodes when the client still
  cannot take HEVC.
* Good, because a bad encode cannot delete the Remux.
* Bad, because Chrome and Firefox often still transcode HEVC. The iGPU
  path is unchanged.
* Bad, because the live Ultra-HD profile still has Remux off until the
  pilot replace looks right. Turning Remux on before that re-downloads
  large files the encoder is not yet allowed to replace automatically.
* Bad, because QSV and Jellyfin share the iGPU. One encode at a time;
  playback is not paused.

## Validation

`make test-media-optimize`. A clip that does not replace the source:
`make media-optimize FILE='…' SECONDS=20`. Runbook:
[media-automation.md](../runbooks/media-automation.md).

## More Information

Service doc: [media-automation.md](../services/media-automation.md).
Bazarr still owns `.srt`
([2026-09-11-bazarr-external-subs](2026-09-11-bazarr-external-subs.md)).
Tdarr stays a possible later port of these settings, not this pilot.
