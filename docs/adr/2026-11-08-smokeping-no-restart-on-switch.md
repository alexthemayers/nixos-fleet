---
status: accepted
date: 2026-11-08
---

# The smokeping exporter is not restarted by a switch

## Context and Problem Statement

`prometheus-smokeping-exporter` resolves every target once at startup and
exits 1 on a miss. The 2026-11-08 `flake.lock` bump moved Tailscale, so the
`xcloud-caddy` switch restarted `tailscaled`; MagicDNS was gone for a few
seconds, the restarted exporter failed to resolve `xcloud-postgres`, and
`switch-to-configuration` counted the unit in auto-restart as failed.
`deploy-rs` then rolled the host back, stopping Caddy and oauth2-proxy twice
(about 30 s of edge downtime). The unit already had `Restart=always` and
`after=nss-lookup.target`; neither covers that. How is a Tailscale bump
switched without failing activation?

## Decision Drivers

* `xcloud-caddy` and `xcloud-postgres` are single points of failure
  ([2026-09-07-no-internal-lb](2026-09-07-no-internal-lb.md)); a rolled-back
  switch is an outage.
* A probe exporter must not decide whether a deploy succeeds.
* Waiting on every smokeping target (`fleet.waitForHost`) would stall
  activation on hosts that are meant to be down (`gaming`).

## Considered Options

* Keep `Restart=always` and `after=nss-lookup.target`
* Wait for every target before start (`fleet.waitForHost`)
* `restartIfChanged = false` on the exporter unit

## Decision Outcome

Chosen option: "`restartIfChanged = false` on the exporter unit", because the
running exporter is left alone through the switch, so a `tailscaled` restart
cannot fail activation.

* `config/observability.nix` sets it; `config/eval-guards.nix` fails
  evaluation if the exporter is enabled without it.
* After a switch, restart the exporter once `tailscaled` has settled
  (`systemctl restart prometheus-smokeping-exporter`;
  [updates.md](../runbooks/updates.md)). Until then it runs the previous
  binary.

### Consequences

* Good, because a Tailscale bump no longer rolls a hub back
* Good, because the guard stops the setting from being dropped silently
* Bad, because the exporter runs the old binary until someone restarts it
* Neutral, because the exporter only reports latency; a stale binary loses
  nothing

## Validation

* `make lint` fails with `prometheus-smokeping-exporter must set
  restartIfChanged = false` when the setting is removed (checked by flipping
  it on 2026-11-08).
* `xcloud-caddy` switches with the new Tailscale and deploy-rs confirms.

## Pros and Cons of the Options

### Keep `Restart=always` and `after=nss-lookup.target`

* Bad, because it is what failed

### Wait for every target

* Bad, because an offline target stalls activation up to the wait cap

### `restartIfChanged = false` (chosen)

* Good, because no restart means no startup race
* Bad, because a manual restart follows the switch
