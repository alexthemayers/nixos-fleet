---
status: accepted
date: 2026-11-10
---

# Store Movies and Shows as AV1 with an Opus pair

## Context and Problem Statement

The fleet encode was HEVC at 60 Mbps with E-AC3 and AAC. Browsers
still transcode that HEVC. What should the library file be now that
Tdarr is the encoder?

## Decision Drivers

* One video codec. HEVC is not a finished file.
* The apps-host iGPU encodes it. No software AV1 encoder.
* Surround stays surround, with a stereo track beside it.
* A file that already matches is not encoded again.
* Dolby Vision with no HDR10 base is left in place.

## Considered Options

* Keep the HEVC encode
* AV1, 40 Mbps ceiling, Opus 5.1 plus Opus stereo, via `av1_qsv`

## Decision Outcome

Chosen option: "AV1, 40 Mbps ceiling, Opus 5.1 plus Opus stereo, via
`av1_qsv`", because browsers can Direct Play AV1 and the ceiling is
the one the operator set.

`scripts/media_optimize_plan.py` is the spec. The Tdarr plugin
`Tdarr_Plugin_fleet_hevc` is a transcription of it. The id is
unchanged so a stack saved in the UI keeps calling the file. Video
must be AV1. VBR average is 90% of the ceiling (36 Mbps) when the
source video is above 40 Mbps, otherwise 90% of the source bitrate.
AV1 that is already the right depth and at or under 40 Mbps is
copied; only the audio and image subtitles change. A source with
surround becomes Opus 5.1 at 384 kbps (`-mapping_family 1`) plus Opus
stereo at 128 kbps. A stereo source becomes one Opus track at 128
kbps. Other audio tracks are dropped. HDR10 and HLG stay 10-bit.
Profile 5 and compatibility id 0 are refused before ffmpeg. PGS and
VobSub are dropped. Remux `BPS` and `NUMBER_OF_*` tags are stripped.
The GOP is about two seconds. Tdarr replaces the file at the same
path. There is no rename.

A missing bitrate is calculated from size and duration. If those are
missing too, the file is left in place.

### Consequences

* Good, because Chrome and Firefox can Direct Play the file.
* Bad, because older iPhones and Litefin may transcode AV1.
* Bad, because a file already encoded as HEVC, including The Odyssey
  `FleetHDR` file, is encoded again on the next library scan.
* Bad, because Tdarr replaces the file when ffmpeg exits 0. There is
  no separate colour or duration check before the source is removed.

## Validation

`make test-media-optimize`. The plugin source is part of that test.
Runbook: [media-automation.md](../runbooks/media-automation.md).

## More Information

Service doc: [media-automation.md](../services/media-automation.md).
Who runs the encode:
[2026-11-10-tdarr-follows-the-ui](2026-11-10-tdarr-follows-the-ui.md).
Bazarr still owns `.srt`
([2026-09-11-bazarr-external-subs](2026-09-11-bazarr-external-subs.md)).
