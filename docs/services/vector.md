# Vector

Vector ships each host's journal to Loki on `proxmox-observability-debian`
and exposes its own metrics on `:9598`. Decision:
[2026-11-06-shared-vector-pipeline](../adr/2026-11-06-shared-vector-pipeline.md).
Earlier choice of Vector over Alloy:
[2026-09-08-vector-replaces-alloy](../adr/2026-09-08-vector-replaces-alloy.md).

## One pipeline, three consumers

| Consumer | Where it is defined | Host label |
|---|---|---|
| NixOS hosts (`xcloud-*`, `gaming`) | `config/observability.nix` | `networking.hostName` |
| Debian guests | `fleet.debian_guest` role `monitoring`, `templates/vector.yaml.j2` | `debian_guest_tailscale_hostname` |
| Proxmox host | `ansible/roles/vector/templates/vector.yaml.j2` | `proxmox` |

All three read two shared files:

- `config/vector/journal-remap.vrl`: the journal remap. `@host@` is
  replaced per host. Postgres log parsing stays in
  `config/observability.nix` because only the Postgres host has that source.
- `config/vector/loki-sink.json`: labels (`job`, `host`, `service`,
  `syslog_id`, `syslog_facility`), the 256 MiB disk buffer that blocks when
  full, JSON encoding, and `out_of_order_action: accept`.

The Ansible roles resolve `config/vector/` from `playbook_dir`
(`ansible/` for the hypervisor, the collection's `playbooks/` for guests);
`make check-vector-config` checks both defaults point at the repo's
`config/vector/`.

Those paths are written into `scripts/check-vector-config.py` on purpose
(`GUEST_TEMPLATE`, `PVE_TEMPLATE`, `CONFIG_DIR_DEFAULTS`, `NIX_HOSTS`), so the
check cannot pass by following a moved file. If you add a consumer, move a role
or rename a defaults variable, update those constants in the same change;
the check fails with a missing-file or missing-variable error until you do.

Each consumer sets only `inputs` and `endpoint` on the sink and its own
`journald` source. NixOS hosts read the whole journal
(`current_boot_only = false`). Debian trixie is systemd 257, where Vector
rejects that (seen on 0.57; the apt pin is 0.61.0), so the Debian guests and
the Proxmox host use `true`.

The Debian guests and the Proxmox host install Vector from the Datadog apt repo
at a pinned version, `debian_guest_vector_version` and `vector_version`
(`0.61.0-1`), so a repo update cannot change the pipeline under a deploy. The
NixOS hosts take theirs from nixpkgs (0.62.0 at the 2026-11-22 lock; the apt
repo tops out at 0.61.0-1). `make check-vector-config` fails if the
two pins differ. To bump: change both, run the check, then deploy the guests
and the hypervisor.

## Change the pipeline

Edit the shared file, then run `make check-vector-config`. It renders five
configs (the three NixOS hosts, the one guest template that serves all four
Debian guests, and the hypervisor template), fails if one differs from the
shared files, and runs `vector validate` on each render. On Darwin, set `ALLOW_NO_VECTOR=1` to skip
the validate step; CI runs it.

Roll out with `make deploy-host HOST=...` (NixOS), `make deploy-debian-*`
(guests), and `make deploy-proxmox-host` (hypervisor). A Vector restart
re-reads the journal cursor, so no lines are lost.

## Memory

`MemoryHigh=192M` / `MemoryMax=256M` fleet default; `xcloud-postgres` is
lower (see [memory.md](../memory.md)). A Loki outage fills the disk buffer, not the
heap.

## Alerting

- `VectorTargetDown`: Prometheus cannot scrape `:9598`.
- `LokiClientDrops`: Vector dropped or failed Loki writes.

Dashboard: `fleet-vector`. See [monitoring.md](../monitoring.md) and
[loki.md](loki.md).
