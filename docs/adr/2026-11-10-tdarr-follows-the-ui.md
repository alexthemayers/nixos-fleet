---
status: accepted
date: 2026-11-10
---

# Tdarr's pause and workers stay where the UI put them

## Context and Problem Statement

Tdarr was installed paused, with every worker count pinned to 0, and a
deploy wrote that pause back. The operator has since started a library
in the UI. Should a later deploy keep pausing that pipeline?

## Decision Drivers

* The UI is where libraries, workers, and pause are set.
* A deploy must not zero those workers or stop a job to edit the
  database.
* Installing the container still must not invent a library.

## Considered Options

* The role pauses Tdarr and pins workers at 0 on every deploy
* The role installs Tdarr and the plugin, and leaves pause and
  workers alone

## Decision Outcome

Chosen option: "The role installs Tdarr and the plugin, and leaves
pause and workers alone", because the pipeline is already running
from the UI.

The apps role copies `Tdarr_Plugin_fleet_hevc.js` and starts the unit
if it is stopped. It does not set `pauseAllNodes`, does not write
worker limits, and does not export the four `*Workers` variables.
Libraries are not created from git. Anime and documentaries are not
added by the role.

The new plugin is read when Tdarr starts. Restart it while the queue
is held, then unpause and rescan. Do not wipe the job database.

### Consequences

* Good, because a deploy no longer pauses a pipeline the operator
  started.
* Bad, because a restart while a job is running kills that job. Hold
  the queue first.
* Bad, because nothing in git turns the workers back off.

## Validation

The pause tasks and the worker env pins are absent from
`roles/apps/tasks/tdarr.yml` and the tdarr entry in
`roles/apps/defaults/main.yml`.

## More Information

The encode itself:
[2026-11-10-av1-opus-encode](2026-11-10-av1-opus-encode.md).
Service doc: [media-automation.md](../services/media-automation.md).
