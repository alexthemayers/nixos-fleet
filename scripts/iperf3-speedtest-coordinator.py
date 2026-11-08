#!/usr/bin/env python3
"""Coordinated iperf3 throughput mesh daemon.

Every mesh peer runs this. Scheduling is epoch-based so only one directed
pair runs every 10s. Identity for slot matching is FLEET_IPERF_NODE (MagicDNS
short name) when set, otherwise the OS hostname. Textfile metrics go to
FLEET_IPERF_PROM_DIR (NixOS node_exporter vs Debian package paths differ).

The iperf3 binary is FLEET_IPERF3_BIN when set (both unit definitions set it to
an absolute path), otherwise `iperf3` from PATH.

Pairs that leave the home site run capped at WAN_CAP. The exported bits per
second for those pairs is therefore the cap, not the link: a flat 120 Mbps is
healthy, and manual uncapped runs reach roughly 250-300 Mbps. Local
proxmox-to-proxmox pairs run uncapped. docs/monitoring.md
"""
from __future__ import annotations

import json
import os
import socket
import subprocess
import tempfile
import time

# MagicDNS names. Keep in sync with docs/monitoring.md peer list.
NODES = [
    "proxmox-dev",
    "proxmox-applications-debian",
    "proxmox-gitlab-debian",
    "proxmox-observability-debian",
    "xcloud-caddy",
    "xcloud-postgres",
]


# Cross-site (WAN/Tailscale) pairs are capped so the 2 s test cannot choke the
# link that carries real traffic. Do not raise it without reading
# docs/monitoring.md: the WAN alerts assume this value.
WAN_CAP = "120M"


def iperf_command(source_node: str, target_node: str, binary: str | None = None) -> list[str]:
    """The iperf3 client command for one directed pair."""
    binary = binary or os.environ.get("FLEET_IPERF3_BIN") or "iperf3"
    is_local = source_node.startswith("proxmox-") and target_node.startswith("proxmox-")
    cmd = [binary, "-c", target_node, "-t", "2", "-J"]
    if not is_local:
        cmd += ["-b", WAN_CAP]
    return cmd


def main() -> None:
    nodes = list(NODES)
    n = len(nodes)
    total_pairs = n * (n - 1)

    pairs = []
    for i in range(n):
        for j in range(n):
            if i != j:
                pairs.append((nodes[i], nodes[j]))

    my_hostname = os.environ.get("FLEET_IPERF_NODE") or socket.gethostname().split(".")[0]
    prom_dir = os.environ.get(
        "FLEET_IPERF_PROM_DIR", "/var/lib/prometheus-node-exporter"
    )
    prom_file = os.path.join(prom_dir, "iperf3.prom")
    daemon_prom_file = os.path.join(prom_dir, "iperf3_daemon.prom")

    try:
        os.makedirs(prom_dir, exist_ok=True)
        with open(daemon_prom_file + ".tmp", "w", encoding="utf-8") as f:
            f.write(
                "# HELP node_network_throughput_iperf3_daemon_active "
                "Indicates that the iperf3 test daemon is active\n"
            )
            f.write(
                "# TYPE node_network_throughput_iperf3_daemon_active gauge\n"
            )
            f.write(
                f'node_network_throughput_iperf3_daemon_active{{host="{my_hostname}"}} 1\n'
            )
        os.chmod(daemon_prom_file + ".tmp", 0o644)
        os.replace(daemon_prom_file + ".tmp", daemon_prom_file)
        print("Initial daemon status file written.")
    except OSError as e:
        print(f"Failed to write daemon status file: {e}")

    results_db: dict[str, tuple[float, float, int, int]] = {}
    if os.path.exists(prom_file):
        try:
            loaded: dict[str, dict[str, float | int]] = {}
            with open(prom_file, encoding="utf-8") as f:
                for line in f:
                    if not (
                        line.startswith("node_network_throughput_iperf3_")
                        and "target=" in line
                    ):
                        continue
                    parts = line.strip().split(" ")
                    if len(parts) != 2:
                        continue
                    metric_name_and_labels, val_str = parts
                    val = float(val_str) if "." in val_str else int(val_str)
                    metric_name = metric_name_and_labels.split("{")[0]
                    target = metric_name_and_labels.split('target="')[1].split('"')[0]
                    if target not in loaded:
                        loaded[target] = {
                            "upload": 0,
                            "download": 0,
                            "failed": 0,
                            "timestamp": 0,
                        }
                    if metric_name == "node_network_throughput_iperf3_upload_bps":
                        loaded[target]["upload"] = val
                    elif metric_name == "node_network_throughput_iperf3_download_bps":
                        loaded[target]["download"] = val
                    elif metric_name == "node_network_throughput_iperf3_test_failed":
                        loaded[target]["failed"] = val
                    elif (
                        metric_name
                        == "node_network_throughput_iperf3_last_run_timestamp"
                    ):
                        loaded[target]["timestamp"] = int(val)

            current = set(nodes)
            results_db = {
                tgt: (
                    float(d["upload"]),
                    float(d["download"]),
                    int(d["failed"]),
                    int(d["timestamp"]),
                )
                for tgt, d in loaded.items()
                if tgt in current
            }
            print(f"Successfully loaded {len(results_db)} historical targets from {prom_file}")
        except (OSError, ValueError, IndexError) as e:
            print(f"Failed to load historical targets: {e}")
            results_db = {}

    print(f"Starting coordinated speedtest daemon on host: {my_hostname}")

    while True:
        now = time.time()
        time.sleep(10 - (now % 10))

        epoch = int(time.time())
        slot = epoch // 10
        pair_idx = slot % total_pairs

        source_node, target_node = pairs[pair_idx]

        if my_hostname != source_node:
            continue

        print(f"[{epoch}] My turn to run speedtest targeting: {target_node}")
        upload_bps = 0.0
        download_bps = 0.0
        failed = 0

        try:
            cmd = iperf_command(source_node, target_node)

            res = subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                timeout=5,
                check=False,
            )
            if res.returncode == 0:
                data = json.loads(res.stdout)
                upload_bps = (
                    data.get("end", {}).get("sum_sent", {}).get("bits_per_second", 0)
                )
                download_bps = (
                    data.get("end", {})
                    .get("sum_received", {})
                    .get("bits_per_second", 0)
                )
            else:
                print(f"iperf3 test failed: {res.stderr}")
                failed = 1
        except subprocess.TimeoutExpired:
            print("iperf3 test timed out after 5 seconds")
            failed = 1
        except (OSError, json.JSONDecodeError, ValueError) as e:
            print(f"Unexpected error running speedtest: {e}")
            failed = 1

        try:
            results_db[target_node] = (upload_bps, download_bps, failed, epoch)

            os.makedirs(prom_dir, exist_ok=True)
            with tempfile.NamedTemporaryFile(
                "w", dir=prom_dir, delete=False, encoding="utf-8"
            ) as tf:
                tf.write(
                    "# HELP node_network_throughput_iperf3_upload_bps "
                    "Active network upload throughput in bps\n"
                )
                tf.write("# TYPE node_network_throughput_iperf3_upload_bps gauge\n")
                for tgt, (up, down, fail, ts) in results_db.items():
                    tf.write(
                        f'node_network_throughput_iperf3_upload_bps{{target="{tgt}"}} {up}\n'
                    )

                tf.write(
                    "# HELP node_network_throughput_iperf3_download_bps "
                    "Active network download throughput in bps\n"
                )
                tf.write("# TYPE node_network_throughput_iperf3_download_bps gauge\n")
                for tgt, (up, down, fail, ts) in results_db.items():
                    tf.write(
                        f'node_network_throughput_iperf3_download_bps{{target="{tgt}"}} {down}\n'
                    )

                tf.write(
                    "# HELP node_network_throughput_iperf3_test_failed "
                    "Indicates if the last iperf3 speedtest failed\n"
                )
                tf.write("# TYPE node_network_throughput_iperf3_test_failed gauge\n")
                for tgt, (up, down, fail, ts) in results_db.items():
                    tf.write(
                        f'node_network_throughput_iperf3_test_failed{{target="{tgt}"}} {fail}\n'
                    )

                tf.write(
                    "# HELP node_network_throughput_iperf3_last_run_timestamp "
                    "Unix timestamp of the last speedtest run\n"
                )
                tf.write(
                    "# TYPE node_network_throughput_iperf3_last_run_timestamp gauge\n"
                )
                for tgt, (up, down, fail, ts) in results_db.items():
                    tf.write(
                        f'node_network_throughput_iperf3_last_run_timestamp{{target="{tgt}"}} {ts}\n'
                    )

                tempname = tf.name

            os.chmod(tempname, 0o644)
            os.replace(tempname, prom_file)
        except OSError as e:
            print(f"Failed to write prometheus metrics file: {e}")


if __name__ == "__main__":
    main()
