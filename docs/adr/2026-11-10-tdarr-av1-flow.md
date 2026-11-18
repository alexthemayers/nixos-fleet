---
status: accepted
date: 2026-11-10
---

# Movies encode runs as a Tdarr Flow, not the classic local plugin

## Context and Problem Statement

The fleet AV1 contract lived in a classic local plugin
(`Tdarr_Plugin_fleet_hevc`). Note 373 on MR !45 rejected drop-in
community AV1 plugins. How should Movies get backup, pre-replace
checks, in-place replace, and *arr notify without growing that classic
plugin?

## Decision Drivers

* Keep the AV1 / Opus / refuse-DV contract in
  [2026-11-10-av1-opus-encode](2026-11-10-av1-opus-encode.md).
* Prefer Tdarr Community flow plugins for backup, health, size,
  duration, permissions, replace, and notify.
* Classify must stay fleet-owned and tested in CI.
* A deploy must not clear `pauseAllNodes` or worker counts
  ([2026-11-10-tdarr-follows-the-ui](2026-11-10-tdarr-follows-the-ui.md)).
* Shows stay off this path for now.

## Considered Options

* Keep growing `Tdarr_Plugin_fleet_hevc`
* Drop-in Boosh / samssausages / systemdbrew AV1 plugins
* Tdarr Flow of Community plugins plus fleet classify Custom JS

## Decision Outcome

Chosen option: "Tdarr Flow of Community plugins plus fleet classify
Custom JS", because the Community plugins already cover backup and
gates, and only the bitrate / Opus / DV rules need fleet code.

The flow id is `fleet-av1`. Ansible copies the flow JSON, classify JS,
and apply JS, then runs `attach_fleet_av1_flow.py` against the live
Tdarr API. That script injects classify/apply source and the Radarr /
Sonarr `ApiKey` values from their `config.xml` files (never committed),
upserts the flow, points the Movies library at it (`settingsFlows`,
empty `pluginIDs`), and deletes the classic local plugin file. It does
not change pause or workers.

Classify builds the same ffmpeg plan as
`scripts/media_optimize_plan.py`. Stock Set Video Encoder is not used
for the encode line: its QSV path is not the fleet VAAPI→QSV VBR
command. Begin Command / Execute are also unused: Execute 1.0.0 throws
when every stream is marked removed before it reads
`overallOuputArguments`. A Custom JS step runs `args.ffmpegPath` with
the classify argv instead. The node creates each job directory as
`./tdarr-workDir2-<job>` under `/app/Tdarr_Node` (Rust workers keep
that cwd and realpath the binary for config). A host `ExecStartPost`
copies the image's `/app/Tdarr_Node` onto NFS
`jellyfin/cache/tdarr-temp/node-home` (once per image id) and
bind-mounts that directory over `/app/Tdarr_Node`, so job dirs leave
the guest root overlay without breaking `/app/configs`. Kernel
overlayfs cannot use NFS as upperdir; a symlink farm aside the image
makes ExePath resolve under `/temp` and the node looks for configs
there. The node run script waits until `/proc/self/mountinfo` lists
`/app/Tdarr_Node` as its own mount (a file marker on NFS would survive
restarts and let the node start on the overlay before the bind). The
Movies library cache is `/temp` (the NFS
`jellyfin/cache/tdarr-temp` volume). A cache of `.` made Tdarr treat
the server/node tree as cache and is rejected by
`attach_fleet_av1_flow.py`. Job directories still live under the
bound `/app/Tdarr_Node` (not under library cache).
`NODE_OPTIONS=--require` loads a patch into every Node process in the
container. It resolves a require id that contains `tdarr-workDir` and
ends in `/script.js` against the worker cwd, and leaves every other
require alone. A Tdarr release that renames that directory turns the
hook off. The patch stays outside the plugin tree: a read-only mount
there makes plugin sync fail and the community plugins never arrive.
Classify runs before backup so skip and refuse paths do not copy into
`tdarr/backup/`. Output 1 encodes, 2 skips (already fleet), 3 refuses.
Output 2 of the `av1_qsv` check throws. An unconnected output is
Tdarr's not-required verdict and retires the file. Backup is
`/mnt/nfs/media/arr-stack/tdarr/backup/` with relative paths. Failed
duration (~2%), thorough QSV health, size (output ≤ source; size gate
`lessThan` is 100.5 so equality passes), or audio count checks leave
the original. There is no Require Review step: `replaceOriginalFile`
writes the encode over the media source and Tdarr removes the job
directory from the node. After replace, notify local Radarr then
Sonarr; a notify miss does not undo the replace. There is still no post-encode colour/HDR
verify like `media_optimize_plan.py` `verify()`; #19 stays open until
a deliberate failed check and a pilot `ffprobe` of HDR10 mastering
metadata.

### Consequences

* Good, because backup and pre-replace checks are first-class.
* Good, because the classic plugin leaves git and the Movies stack.
* Bad, because the first flow JSON is hand-authored; UI edits must be
  re-exported into git or they drift.
* Bad, because Shows is still unattached.

## Validation

`make test-media-optimize` covers classify fixtures and an attach
dry-run. After `make deploy-debian-guest` with `--tags tdarr`, Movies
`flowId` is `fleet-av1` and `pluginIDs` is empty while pause is
unchanged.

## More Information

Service doc: [media-automation.md](../services/media-automation.md).
Runbook: [media-automation.md](../runbooks/media-automation.md).
Format ADR: [2026-11-10-av1-opus-encode](2026-11-10-av1-opus-encode.md).
