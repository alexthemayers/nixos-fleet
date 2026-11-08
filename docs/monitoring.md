# Performance & Network Monitoring Architecture

This document describes the design and implementation of the network performance, latency, and system log monitoring
frameworks deployed across the `nixos-fleet` infrastructure.

---

## 📡 Distributed Bandwidth Monitoring (`iperf3-speedtest-coordinator`)

* **Script:** [scripts/iperf3-speedtest-coordinator.py](../scripts/iperf3-speedtest-coordinator.py)
  (shared peer list and scheduler).
* **NixOS:** [config/network-testing.nix](../config/network-testing.nix);
  [config/observability.nix](../config/observability.nix) sets
  `fleet.networkTesting.enable = true`
  ([ADR](adr/2026-09-06-iperf3-mesh-on.md)).
* **Debian Proxmox guests:** monitoring role installs `iperf3 -s` and the
  same coordinator
  ([ADR](adr/2026-11-07-iperf-mesh-debian-guests.md)).

**Peers (MagicDNS):** `proxmox-dev`, `proxmox-applications-debian`,
`proxmox-gitlab-debian`, `proxmox-observability-debian`, `xcloud-caddy`,
`xcloud-postgres`. Slot identity uses `FLEET_IPERF_NODE` (needed on the
builder, whose OS hostname is `proxmox-dev-debian`).

WAN/cross-site pairs stay capped at 120 Mbps. Set `fleet.networkTesting.enable = false` on a NixOS host
only while investigating load on that box.

### System Architecture

To continuously verify inter-node bandwidth across local networks and remote Cloud links without saturating the network
interface cards (NICs), the fleet runs a custom distributed testing daemon.

```
+-----------+                    +-----------+
|  Host A   | --- (iperf3) ----> |  Host B   |
| (Source)  |                    | (Target)  |
+-----------+                    +-----------+
      | (write .prom)
      v
[Node Exporter]
      | (scrape)
      v
[Prometheus]
```

### Execution & Scheduling Mechanics

1. **Peer List:** The daemon maintains a list of all active fleet hosts.
2. **Pairwise Matrix:** It generates a directed pair list of every source-to-target permutation.
3. **Epoch Time Slot Routing:**
    * To prevent multiple hosts from running tests simultaneously (which would corrupt bandwidth measurements),
      scheduling is derived from the Unix epoch:
      $$\text{slot} = \lfloor \frac{\text{epoch}}{10} \rfloor$$
      $$\text{pair\_index} = \text{slot} \pmod{\text{total\_pairs}}$$
    * Every 10 seconds, only the node designated as the "source" for that slot runs an active `iperf3` client test
      against the "target" node.
4. **Traffic Control:**
    * For local Proxmox-to-Proxmox virtual machines, the speedtest runs unrestricted.
    * For WAN/Tailscale targets (e.g. `xcloud-caddy` or `xcloud-postgres`), bandwidth is capped at **120 Mbps** (
      `-b 120M`, `WAN_CAP` in the script) to prevent connection choking. The cap is intentional. The exported
      value for those pairs **is the cap, not the link**: manual uncapped runs reach roughly 250-300 Mbps, and a flat
      120 Mbps series is healthy. `TailscaleNodeThroughputLowWAN` (below 100 Mbps) therefore detects a degraded
      path, not a tuning gap. Do not raise the cap without revisiting that alert.
    * The binary is `FLEET_IPERF3_BIN` (`/usr/bin/iperf3` in the Debian unit, the Nix store path in
      `config/network-testing.nix`); it falls back to `iperf3` on `PATH` when unset.
5. **Persistence & Reporting:**
    * Test results are written to `/var/lib/prometheus-node-exporter/iperf3.prom`.
    * The database of results persists across daemon restarts to avoid empty metrics fields.

### Exposed Metrics

* `node_network_throughput_iperf3_upload_bps{host,target}`: Upload rate in
  bits/sec. `host` is the source (node-exporter scrape relabel).
* `node_network_throughput_iperf3_download_bps{host,target}`: Download rate
  in bits/sec.
* `node_network_throughput_iperf3_test_failed{host,target}`: Binary gauge
  (1 = failed/timed out, 0 = successful).
* `node_network_throughput_iperf3_last_run_timestamp{host,target}`: Unix
  timestamp of the last run (success or fail).
* `node_network_throughput_iperf3_daemon_active{host}`: Written once when
  the coordinator starts. Prefer
  `systemd_unit_state{name="iperf3-speedtest-coordinator.service",state="active"}`
  for liveness.

Dashboard: Grafana folder `fleet`, `fleet-iperf3`. Alerts in the
`tailscale-mesh` group (`TailscaleNodeThroughputLowLocal`,
`TailscaleNodeThroughputLowWAN`, `TailscaleNodeThroughputTestFailed`) are
listed on [tailscale.md](services/tailscale.md).

---

## ⏱️ Continuous Latency Probing (`prometheus-smokeping-prober`)

* **Implementation:** [config/observability.nix](../config/observability.nix)
* **Target Host:** Deployed on nodes importing the observability config.

### Design

While the speedtest measures bandwidth capacity periodically, latency and packet loss are tracked continuously using the
Prometheus Smokeping Prober.

- **Interval:** Pings targets once per second (`--ping.interval=1s`).
- **Targets:** Internal nodes, hypervisors, and external DNS (`1.1.1.1`) to establish WAN baseline metrics.
  `TailscaleNodeHighPacketLoss` / `HighLatency` ignore `gaming` and
  `m3pro` (same set as `TargetDown`). The probes still run.
- **Startup:** the prober no longer waits on `fleet.waitForHost` units for its targets. Making a latency prober refuse
  to start until every host it probes is reachable defeats its purpose — an unreachable target is exactly the signal it
  exists to report. It starts immediately and records failures as data.
- **Dashboard:** `fleet-smokeping`.
- **Security Sandbox:** The systemd service runs as a non-root `DynamicUser` but is granted raw socket capabilities (
  `CAP_NET_RAW`) to perform ping operations safely:
  ```nix
  serviceConfig = {
    DynamicUser = true;
    CapabilityBoundingSet = [ "CAP_NET_RAW" ];
    AmbientCapabilities = [ "CAP_NET_RAW" ];
  };
  ```

---

## Log forwarding (Vector)

* **Implementation:** [config/observability.nix](../config/observability.nix)
* **Decision:** [ADR](adr/2026-09-08-vector-replaces-alloy.md)

The collector is **Vector** on port `9598` on each node (NixOS and the
Proxmox hypervisor) and forwards to Loki on `proxmox-observability:3100`.

0. **Disk buffer (durability):** The Loki sink uses a 256 MiB disk buffer
   with `when_full = block`. A Loki outage stalls the journal cursor
   instead of dropping lines; journald retains until `SystemMaxUse`.
   Fleet cgroup is `MemoryMax = 256M` so the process cannot grow until
   the host OOMs ([memory.md](memory.md)). `xcloud-postgres` overrides
   that to `MemoryMax = 128M`. Do not use the fleet 256M default on that
   hub.
1. **Systemd journal logs:**
    * Vector reads local systemd journals. Remap aborts events older
      than 1h (Loki rejects unordered writes beyond ~2h).
    * Remap strips the unit suffix (`.service`, `.scope`) into `service`
      and `job` labels.
    * Audit events and security failures (facilities 4 and 10) are tagged
      `syslog_facility = "auth"` or `"audit"`.
    * Log lines are JSON with `message`, `level`, `syslog`, and `process`
      objects.
2. **PostgreSQL JSON logs** (postgres hub only):
    * Reads `/var/lib/postgresql/17/log/*.json` (mode `0640`, Vector in
      group `postgres`).
3. **Metrics:**
    * Prometheus Node Exporter is configured to scrape hardware statistics
      on port `9100`.
    * Specifies custom flags to parse textfile directory outputs:
     ```nix
     extraFlags = [ "--collector.textfile.directory=/var/lib/prometheus-node-exporter" ];
     ```
    * NFS clients also enable `--collector.mountstats` (NixOS
      `config/observability.nix`, Debian guest defaults, Proxmox hypervisor
      ARGS) for per-export `node_mountstats_*`
      ([how-to-configure-nfs-mounts.md](how-to-configure-nfs-mounts.md)).
    * `openFirewall = false`. The node exporter option emits a firewall
      rule with no interface match, which published port `9100` on the
      public NIC of the cloud VMs. `tailscale0` is already a trusted
      interface, so scraping across the tailnet is unaffected.
    * The systemd collector runs with `enable-restart-count`, which is
      what makes `systemd_service_restart_total` available — the series
      the crash-loop alerts are built on. The standalone systemd exporter
      on the Debian guests and the Proxmox host passes the same flag. It was
      missing there until 2026-11-06, so `ServiceCrashLooping` could not
      fire for them and the registry caches on `proxmox-gitlab-debian`
      restart-looped unseen for a day.

The Debian guests also run `unit-memory-throttle.timer` (every 30 s,
`roles/monitoring`). It writes `fleet_unit_memory_high_events_total`,
`fleet_unit_memory_high_bytes` and `fleet_unit_memory_current_bytes` per
capped service to `/var/lib/prometheus/node-exporter/unit-memory.prom`, from
each cgroup's `memory.events`, because no exporter publishes it. A unit over
`MemoryHigh` is throttled rather than killed, and `UnitMemoryThrottled` is the
only thing that sees that. See [prometheus.md](services/prometheus.md)
(Alerting) and [memory.md](memory.md). Test: `make test-unit-memory-throttle`.

`VectorTargetDown` (`up{job="vector"} == 0` for 5m, excluding `gaming` /
`m3pro`) is in the `vector` group in
[`roles/observability/files/rules.yaml`](../collections/ansible_collections/fleet/debian_guest/roles/observability/files/rules.yaml). Dashboard:
`fleet-vector`.
The `vector` scrape job must list every host in the `node exporter` job except
`m3pro` (the operator laptop). The apps and GitLab guests ran Vector unscraped
until 2026-11-08, so `VectorTargetDown` could not fire for them;
`scripts/check-prometheus-scrapes.py` now fails CI on that drift.

---

## Alertmanager

Alertmanager runs on **`proxmox-observability-debian`** only. There is no
gossip cluster. After a deploy:

```bash
ssh root@proxmox-observability-debian \
  curl -sS http://127.0.0.1:9093/api/v2/status
```

Disk alerts are grouped by `alertname+instance+device`. One ntfy post per
group (see [services/ntfy.md](services/ntfy.md)).
