---
status: accepted
date: 2026-11-07
---

# iperf3 mesh includes Ansible Debian Proxmox guests

## Context and Problem Statement

[2026-09-06-iperf3-mesh-on](2026-09-06-iperf3-mesh-on.md) turned the
coordinated throughput mesh on for every NixOS host. After the Proxmox
NixOS guests moved to Ansible Debian VMs, only `proxmox-observability-debian`
still ran `iperf3 -s`. The mesh peer list still named apps, gitlab, and
`proxmox-dev`, so xcloud→those pairs failed with connection refused and
`TailscaleNodeThroughputTestFailed` stayed firing.

## Considered Options

* Drop apps/gitlab/dev from the mesh and only test xcloud↔obs
* Install `iperf3 -s` on every Debian guest, leave the coordinator on NixOS
  only (half the directed pairs never run)
* Install the same server + coordinator on every Debian Proxmox guest,
  share one script with NixOS, identity = MagicDNS short name

## Decision Outcome

Chosen option: "Install the same server + coordinator on every Debian
Proxmox guest, share one script with NixOS, identity = MagicDNS short
name", because the mesh is meant to cover every directed pair among the
six peers the way it did before the guest migration.

1. Single script: [`scripts/iperf3-speedtest-coordinator.py`](../../scripts/iperf3-speedtest-coordinator.py).
2. NixOS: [`config/network-testing.nix`](../../config/network-testing.nix)
   runs it; Debian: monitoring role installs it for every guest.
3. `FLEET_IPERF_NODE` is the MagicDNS name (`proxmox-dev` on the builder
   whose OS hostname is `proxmox-dev-debian`).
4. Textfile dir: NixOS `/var/lib/prometheus-node-exporter`, Debian
   `/var/lib/prometheus/node-exporter` via `FLEET_IPERF_PROM_DIR`.

### Consequences

Full 6×5 directed mesh again. Observability no longer owns a one-off
iperf unit; monitoring does. Extends
[2026-09-06-iperf3-mesh-on](2026-09-06-iperf3-mesh-on.md) to Ansible
guests. Facts: [monitoring.md](../monitoring.md).
