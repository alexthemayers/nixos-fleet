#!/usr/bin/env python3
"""Tests for scripts/iperf3-speedtest-coordinator.py command construction.

The coordinator caps cross-site pairs at 120 Mbps on purpose, so the exported
value for those pairs is the cap, not the link (docs/monitoring.md). Local
Proxmox pairs run uncapped. These tests pin that split and the explicit iperf3
binary path both unit definitions set.
"""

import importlib.util
import os
import re
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts/iperf3-speedtest-coordinator.py"


def load():
    spec = importlib.util.spec_from_file_location("iperf_coordinator", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class CommandTests(unittest.TestCase):
    def setUp(self):
        self.mod = load()
        # The tests must not inherit the operator's environment.
        patcher = mock.patch.dict(os.environ, {}, clear=False)
        patcher.start()
        self.addCleanup(patcher.stop)
        os.environ.pop("FLEET_IPERF3_BIN", None)

    def test_local_pair_is_uncapped(self):
        cmd = self.mod.iperf_command("proxmox-dev", "proxmox-gitlab-debian")
        self.assertEqual(cmd, ["iperf3", "-c", "proxmox-gitlab-debian", "-t", "2", "-J"])
        self.assertNotIn("-b", cmd)

    def test_every_cross_site_pair_is_capped_at_120m(self):
        for source, target in (
            ("proxmox-dev", "xcloud-caddy"),
            ("proxmox-applications-debian", "xcloud-postgres"),
            ("xcloud-caddy", "proxmox-gitlab-debian"),
            ("xcloud-postgres", "xcloud-caddy"),
        ):
            cmd = self.mod.iperf_command(source, target)
            self.assertEqual(cmd[cmd.index("-b") + 1], "120M", (source, target))

    def test_cap_constant_is_120m(self):
        # The WAN alert threshold (100 Mbps) assumes this; see docs/monitoring.md.
        self.assertEqual(self.mod.WAN_CAP, "120M")

    def test_full_mesh_split_is_local_uncapped_and_wan_capped(self):
        nodes = self.mod.NODES
        capped = uncapped = 0
        for a in nodes:
            for b in nodes:
                if a == b:
                    continue
                cmd = self.mod.iperf_command(a, b)
                both_local = a.startswith("proxmox-") and b.startswith("proxmox-")
                self.assertEqual("-b" in cmd, not both_local, (a, b))
                capped += "-b" in cmd
                uncapped += "-b" not in cmd
        self.assertEqual((uncapped, capped), (12, 18))

    def test_explicit_binary_argument_wins(self):
        os.environ["FLEET_IPERF3_BIN"] = "/from/env"
        cmd = self.mod.iperf_command("proxmox-dev", "xcloud-caddy", binary="/explicit/iperf3")
        self.assertEqual(cmd[0], "/explicit/iperf3")

    def test_env_binary_is_used(self):
        os.environ["FLEET_IPERF3_BIN"] = "/usr/bin/iperf3"
        self.assertEqual(self.mod.iperf_command("proxmox-dev", "xcloud-caddy")[0], "/usr/bin/iperf3")

    def test_empty_env_falls_back_to_path_lookup(self):
        os.environ["FLEET_IPERF3_BIN"] = ""
        self.assertEqual(self.mod.iperf_command("proxmox-dev", "xcloud-caddy")[0], "iperf3")


class WiringTests(unittest.TestCase):
    def test_debian_unit_sets_an_absolute_binary(self):
        tasks = (
            ROOT / "collections/ansible_collections/fleet/debian_guest/roles/monitoring/tasks/main.yml"
        ).read_text()
        self.assertRegex(tasks, r"(?m)^\s+Environment=FLEET_IPERF3_BIN=/usr/bin/iperf3$")

    def test_nixos_unit_sets_the_store_binary(self):
        nix = (ROOT / "config/network-testing.nix").read_text()
        self.assertIn('"FLEET_IPERF3_BIN=${pkgs.iperf3}/bin/iperf3"', nix)

    def test_peers_match_the_documented_list(self):
        docs = (ROOT / "docs/monitoring.md").read_text()
        for node in load().NODES:
            self.assertIn(f"`{node}`", docs, f"{node} missing from docs/monitoring.md peers")

    def test_docs_state_the_cap_is_the_value(self):
        docs = (ROOT / "docs/monitoring.md").read_text()
        self.assertRegex(docs, r"(?s)is the cap, not the link")
        self.assertIn("FLEET_IPERF3_BIN", docs)

    def test_script_uses_the_helper_not_an_inline_command(self):
        text = SCRIPT.read_text()
        self.assertIn("cmd = iperf_command(source_node, target_node)", text)
        self.assertIsNone(re.search(r'\["iperf3", "-c"', text))


if __name__ == "__main__":
    unittest.main()
