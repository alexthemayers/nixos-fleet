---
status: accepted
date: 2026-11-11
---

# GitLab CI pins nixos/nix and pulls it when the tag is missing

## Context and Problem Statement

GitLab jobs use the `nixos/nix` image
([2026-11-05-ci-lint-only.md](2026-11-05-ci-lint-only.md)). The name was
unpinned, and the runner's effective pull policy was `always`. Every job
asked the registry for `latest`. The runner on `proxmox-dev` (VM 112) is
registered as `proxmox-gaming-runner`. Runner 19.5.3 allows a job
`pull_policy` only when each entry is in `allowed_pull_policies`, and
that key was unset, so the only allowed policy was `always`. Setting
`pull_policy` in `config.toml` would change every project on that
runner. Which image tag do this repo's jobs run, and when do they pull
it?

## Decision Drivers

* A floating tag plus `always` re-checks the registry on every job
* `if-not-present` alone fails when the tag is not on the runner yet
* Pull policy on the shared runner config would apply to other projects
* A Nix bump in CI should be a commit, not a silent `latest`

## Considered Options

* Leave `nixos/nix` floating with pull policy `always`
* Set `pull_policy` in the shared runner `config.toml`
* Pin `nixos/nix:2.35.6` in `.gitlab-ci.yml` and pull
  `[if-not-present, always]`

## Decision Outcome

Chosen option: "Pin `nixos/nix:2.35.6` in `.gitlab-ci.yml` and pull
`[if-not-present, always]`", because this repo's jobs reuse a local image
and still pull through the registry mirror when the tag is absent. A
newer Nix is a commit that changes the tag.

`default.image` carries the pin and the pull policy, so `test` and
`live-promql` both use it. The helper image stays on the runner default
(`always`). GitHub Actions stays an unpinned `nixos/nix`.

Do not set `pull_policy` in the shared runner `config.toml`. That would
change projects that do not ask. `patch-runner-config.py` adds
`allowed_pull_policies = ["always", "if-not-present"]` when the key is
missing. That only permits a job to ask. Jobs that name no policy still
pull `always`.

### Consequences

* Good, because a warm runner does not pull `nixos/nix` on every job
* Good, because the first job after a tag bump, or after a prune, still
  pulls
* Bad, because the runner keeps the old tag's layers until they are
  pruned
* Bad, because GitHub Actions stays an unpinned `nixos/nix`, so the
  same commit can run a different Nix there than in GitLab
* Neutral, because the helper image still pulls on every job

## Validation

`.gitlab-ci.yml` names `nixos/nix:2.35.6` and
`pull_policy: [if-not-present, always]`.
`make test-patch-runner-config` checks the runner patch adds
`allowed_pull_policies` and does not set `pull_policy`. The next
pipeline log shows that image and an effective pull policy of
`[if-not-present always]`.

## Pros and Cons of the Options

### Leave `nixos/nix` floating with pull policy `always`

* Good, because a new Nix image arrives without a commit
* Bad, because every job hits the registry, and `latest` can change
  under a green history

### Set `pull_policy` in the shared runner `config.toml`

* Good, because every project on the runner would skip a present image
* Bad, because this repo would change pull behaviour for other projects,
  and the helper image would change with them

### Pin `nixos/nix:2.35.6` and pull when the tag is missing

* Good, because the pin and the pull policy stay in this repo
* Good, because a missing tag still pulls
* Bad, because the helper image is unchanged and still uses `always`

## More Information

[gitlab-runner.md](../services/gitlab-runner.md),
[deployments.md](../deployments.md).
