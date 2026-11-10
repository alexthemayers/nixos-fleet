---
status: superseded by [2026-11-10-tdarr-follows-the-ui.md](2026-11-10-tdarr-follows-the-ui.md)
date: 2026-11-10
---

# Tdarr holds the HEVC encode and does not run until unpaused

## Context and Problem Statement

Movies and Shows should be stored as the fleet HEVC encode
([2026-11-10-remux-then-hevc-encode](2026-11-10-remux-then-hevc-encode.md)).
The first files were encoded by `scripts/media-optimize-encode.sh`.
Where should that encode live so an operator can run one file without
a library-wide transcode starting on deploy?

## Decision Drivers

* Same encode as the script: QSV VBR, 60 Mbps ceiling, PGS dropped,
  Remux statistic tags dropped, `hvc1`, two-second GOP.
* Installing the service must not transcode the library.
* Bazarr still owns text subtitles. Tdarr does not burn them in.

## Considered Options

* Keep only the shell script
* Tdarr with a library scan enabled
* Tdarr installed paused, no library, workers at 0, plugin on disk

## Decision Outcome

Chosen option: "Tdarr installed paused, no library, workers at 0,
plugin on disk", because the UI and the GPU node are ready and a
start has nothing to queue.

Tdarr is on `proxmox-applications-debian` (`:8265` web, `:8266`
server), tailnet only. The plugin is
`Tdarr_Plugin_fleet_hevc`. `pauseAllNodes` is set after start.
`transcodegpuWorkers` and the other worker counts are 0. No source
folder is configured. Anime and documentaries are not mounted as
libraries.

Bazarr remains the subtitle writer
([2026-09-11-bazarr-external-subs](2026-09-11-bazarr-external-subs.md)).

### Consequences

* Good, because a deploy does not encode the movie library.
* Good, because one manual file can use the same rules as the script,
  including `hvc1` and a 2 second GOP.
* Bad, because nothing encodes until an operator adds a library,
  assigns the plugin, raises a worker, and clears `pauseAllNodes`.
  A later deploy sets the pause again when it is off, and that
  restart stops a job that was running.
* Bad, because the guest is 12 GiB and Tdarr's 3 GiB cap overlaps
  Jellyfin's 5 GiB cap. Do not run a Tdarr job while Jellyfin or
  `media-optimize` is already on the GPU.

## Validation

`http://proxmox-applications-debian:8265` answers, the node list shows
paused, and the transcode queue stays empty. Blackbox target
`http://proxmox-applications-debian:8265`.

## More Information

Service doc: [media-automation.md](../services/media-automation.md).
