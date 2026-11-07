#!/usr/bin/env python3
"""Unit tests for check-dashboard-jobs.py helpers (no flake eval)."""

from __future__ import annotations

import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "check_dashboard_jobs", ROOT / "scripts" / "check-dashboard-jobs.py"
)
assert SPEC and SPEC.loader
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)


class HostMatchTests(unittest.TestCase):
    hosts = {
        "proxmox-applications-debian",
        "proxmox-observability-debian",
        "gaming",
        "xcloud-caddy",
    }

    def test_exact_match(self) -> None:
        self.assertTrue(
            mod.host_matches_inventory("=", "gaming", self.hosts)
        )
        self.assertFalse(
            mod.host_matches_inventory("=", "proxmox-applications-1", self.hosts)
        )

    def test_regex_matches_at_least_one(self) -> None:
        self.assertTrue(
            mod.host_matches_inventory("=~", "proxmox-.*", self.hosts)
        )
        self.assertFalse(
            mod.host_matches_inventory("=~", "rpi4.*", self.hosts)
        )

    def test_invalid_regex_fails(self) -> None:
        self.assertFalse(
            mod.host_matches_inventory("=~", "[unterminated", self.hosts)
        )


class LiteralExtractTests(unittest.TestCase):
    def test_job_and_host(self) -> None:
        expr = (
            'up{job="node",host="gaming"} + '
            'rate(x{job=~"node|systemd",host=~"proxmox-.*"}[5m])'
        )
        self.assertEqual(sorted(set(mod.job_literals(expr))), ["node", "systemd"])
        pairs = mod.matcher_literals(expr, mod.HOST_RE)
        self.assertEqual(
            sorted(pairs),
            [("=", "gaming"), ("=~", "proxmox-.*")],
        )

    def test_skips_variables(self) -> None:
        expr = 'up{job="$job",host="$host"}'
        self.assertEqual(mod.job_literals(expr), [])
        self.assertEqual(mod.matcher_literals(expr, mod.HOST_RE), [])


class LoadHostsTests(unittest.TestCase):
    def test_load_list(self) -> None:
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
            f.write('["a", "b"]\n')
            path = Path(f.name)
        try:
            self.assertEqual(mod.load_hosts(path), {"a", "b"})
        finally:
            path.unlink()


class GraphiteJobTests(unittest.TestCase):
    def test_metric_job_pairs(self) -> None:
        expr = 'disk_busy{job="truenas_scale"} + up{job="truenas"}'
        pairs = mod.metric_job_pairs(expr)
        self.assertIn(("disk_busy", "=", "truenas_scale"), pairs)
        self.assertIn(("up", "=", "truenas"), pairs)

    def test_graphite_metric_jobs_reads_mapping(self) -> None:
        mapping = (
            "mappings:\n"
            "  - name: disk_busy\n"
            "    labels:\n"
            "      job: truenas\n"
            "    match: x\n"
        )
        with tempfile.NamedTemporaryFile("w", suffix=".yml", delete=False) as f:
            f.write(mapping)
            path = Path(f.name)
        try:
            got = mod.graphite_metric_jobs(path)
            self.assertEqual(got["disk_busy"], {"truenas"})
            self.assertEqual(mod.graphite_job_labels(path), {"truenas"})
        finally:
            path.unlink()

    def test_wrong_graphite_job_detected(self) -> None:
        pairs = mod.metric_job_pairs('disk_busy{job="truenas_scale"}')
        mapped = {"disk_busy": {"truenas"}}
        wrong = [
            (metric, job)
            for metric, _op, job in pairs
            if metric in mapped and job not in mapped[metric]
        ]
        self.assertEqual(wrong, [("disk_busy", "truenas_scale")])

    def test_graphite_match_rejects_backref(self) -> None:
        mapping = (
            "mappings:\n"
            "  - name: physical_memory\n"
            "    labels:\n"
            "      job: truenas\n"
            "    match: 'truenas\\\\.(.*)\\\\.mem\\\\.(available|total)\\\\.\\\\2'\n"
        )
        with tempfile.NamedTemporaryFile("w", suffix=".yml", delete=False) as f:
            f.write(mapping)
            path = Path(f.name)
        try:
            errs = mod.graphite_match_errors(path)
            self.assertTrue(any("backreference" in e for e in errs))
        finally:
            path.unlink()

    def test_graphite_match_ok(self) -> None:
        mapping = (
            "mappings:\n"
            "  - name: physical_memory\n"
            "    labels:\n"
            "      job: truenas\n"
            "    match: 'truenas\\\\.(.*)\\\\.truenas_meminfo\\\\.(.*)'\n"
        )
        with tempfile.NamedTemporaryFile("w", suffix=".yml", delete=False) as f:
            f.write(mapping)
            path = Path(f.name)
        try:
            self.assertEqual(mod.graphite_match_errors(path), [])
        finally:
            path.unlink()


class RemoteWriteAndMountstatsTests(unittest.TestCase):
    def test_has_remote_write_false_on_scrape_only(self) -> None:
        text = "scrape_configs:\n  - job_name: prometheus\n"
        with tempfile.NamedTemporaryFile("w", suffix=".yml", delete=False) as f:
            f.write(text)
            path = Path(f.name)
        try:
            self.assertFalse(mod.has_remote_write(path))
        finally:
            path.unlink()

    def test_mountstats_enabled_in_text(self) -> None:
        self.assertTrue(mod.mountstats_enabled_in_text("--collector.mountstats"))
        self.assertTrue(mod.mountstats_enabled_in_text('enabledCollectors = [ "mountstats" ];'))
        self.assertFalse(mod.mountstats_enabled_in_text("--collector.textfile"))


if __name__ == "__main__":
    raise SystemExit(unittest.main(verbosity=2))
