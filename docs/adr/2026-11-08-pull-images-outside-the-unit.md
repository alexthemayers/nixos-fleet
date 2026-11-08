---
status: accepted
date: 2026-11-08
---

# Podman images are pulled outside the unit's memory cap

## Context and Problem Statement

The apps and observability units run `podman run` on a digest-pinned image, and
`podman run` pulls a missing image inside the unit. The unit template sets
`TMPDIR=/run/user/<uid>`, a tmpfs, and tmpfs pages count against the unit's
`MemoryHigh`. Unpacking layers fills the cap and the kernel throttles the pull
in `mem_cgroup_handle_over_high`. On 2026-11-08 the Vaultwarden 1.37.5 pull sat
for 7 minutes with 41k `memory.high` events while systemd reported the unit
`active` and nothing listened on the port. The same pull took 7 s from a shell
with the cap out of the way. A digest bump on any unit with a small cap hits
this. How is a new image pulled without stalling the unit?

## Decision Drivers

* A throttled unit is not killed and is not `failed`, so it stalls silently.
* Raising every cap to fit a one-off unpack wastes RAM for the life of the unit
  ([memory.md](../memory.md)).
* A digest bump is a normal operation
  ([updates.md](../runbooks/updates.md)); it must not need a rescue.

## Considered Options

* Raise `MemoryHigh` on every unit until a pull fits
* Move `TMPDIR` off the tmpfs for the unit
* Pull in the role, as the app user, before the unit starts

## Decision Outcome

Chosen option: "Pull in the role, as the app user, before the unit starts",
because the pull then runs under no unit cap, with `TMPDIR=/var/tmp`, and the
unit starts from local storage.

* `roles/apps/tasks/container.yml` checks `podman image exists` and pulls only
  when it is missing. Local builds (`localhost/`) are skipped.
* A deploy still does not restart the unit; the operator restarts it and checks
  the running digest ([updates.md](../runbooks/updates.md)).
* `scripts/test_apps_image_pull.py` runs in CI (`make test-apps-image-pull`).

### Consequences

* Good, because a bump no longer depends on the unit's cap
* Good, because the check is idempotent: a deploy with nothing new pulls nothing
* Bad, because the pull is one more step that can fail a deploy, loudly
* Neutral, because the unit keeps `TMPDIR` on the tmpfs; only the pull moved

## Validation

* Keycloak and both Immich images pulled through the new tasks on 2026-11-08
  (about a minute for the three); the check task reported the image missing and
  the pull task ran as the app user.
* `make test-apps-image-pull` passes; five mutations of the role (TMPDIR on
  tmpfs, no local-build skip, unconditional pull, a loose exit-code check, the
  pull after the unit starts) each fail it.

## Pros and Cons of the Options

### Raise `MemoryHigh` on every unit

* Bad, because it holds RAM that only a pull needs

### Move `TMPDIR` off the tmpfs for the unit

* Bad, because the unit still carries the unpack inside its cgroup, and the
  tmpfs is there for a reason (`--read-only` containers need a writable path)

### Pull in the role (chosen)

* Good, because it removes the cause for every unit at once
* Bad, because it adds a task to every unit's deploy
