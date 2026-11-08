#!/usr/bin/env python3
"""Guard unit-memory-throttle.sh (roles/monitoring/files).

UnitMemoryThrottled reads fleet_unit_memory_high_events_total from this
script's textfile. A unit over MemoryHigh is throttled, not killed, and systemd
keeps saying "active": blackbox at 64M and Vaultwarden at 128M both stalled that
way on 2026-11-08 and nothing exported memory.events. The script runs here
against a fake cgroup tree, and the role tasks that install it are pinned.
docs/monitoring.md
"""

import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

try:
    import yaml
except ImportError:
    sys.exit("test_unit_memory_throttle.py needs PyYAML (python3-yaml)")

ROOT = Path(__file__).resolve().parents[1]
ROLE = ROOT / "collections/ansible_collections/fleet/debian_guest/roles/monitoring"
SCRIPT = ROLE / "files/unit-memory-throttle.sh"
TASKS = ROLE / "tasks/main.yml"


class Tree:
    """A fake /sys/fs/cgroup/system.slice and textfile directory."""

    def __init__(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.cg = Path(self.tmp.name) / "system.slice"
        self.out = Path(self.tmp.name) / "textfile"
        self.cg.mkdir()

    def unit(self, name, high, events_high, current, **extra) -> Path:
        d = self.cg / name
        d.mkdir()
        (d / "memory.high").write_text(f"{high}\n")
        # The real file lists low, high, max, oom, ...: `max` is a different
        # counter and must never be read as `high`.
        (d / "memory.events").write_text(
            f"low 0\nhigh {events_high}\nmax {extra.get('max', 0)}\noom 0\noom_kill 0\n"
        )
        (d / "memory.current").write_text(f"{current}\n")
        return d

    def run(self) -> subprocess.CompletedProcess:
        env = dict(
            os.environ,
            FLEET_CGROUP_DIR=str(self.cg),
            FLEET_TEXTFILE_DIR=str(self.out),
        )
        return subprocess.run(["bash", str(SCRIPT)], env=env, capture_output=True, text=True)

    def text(self) -> str:
        return (self.out / "unit-memory.prom").read_text()

    def metrics(self) -> dict:
        found = {}
        for line in self.text().splitlines():
            m = re.match(r'^(\w+)\{name="([^"]+)"\} (\S+)$', line)
            if m:
                found[(m.group(1), m.group(2))] = m.group(3)
        return found


class ScriptTests(unittest.TestCase):
    def setUp(self) -> None:
        self.t = Tree()
        self.addCleanup(self.t.tmp.cleanup)

    def test_a_capped_unit_is_exported_with_all_three_series(self) -> None:
        self.t.unit("blackbox.service", 134217728, 3008635, 67506176)
        r = self.t.run()
        self.assertEqual(r.returncode, 0, r.stderr)
        m = self.t.metrics()
        self.assertEqual(m[("fleet_unit_memory_high_events_total", "blackbox.service")], "3008635")
        self.assertEqual(m[("fleet_unit_memory_high_bytes", "blackbox.service")], "134217728")
        self.assertEqual(m[("fleet_unit_memory_current_bytes", "blackbox.service")], "67506176")

    def test_the_max_counter_is_not_read_as_high(self) -> None:
        self.t.unit("a.service", 100, 7, 1, max=999)
        self.t.run()
        self.assertEqual(self.t.metrics()[("fleet_unit_memory_high_events_total", "a.service")], "7")

    def test_a_unit_with_no_memory_high_is_skipped(self) -> None:
        self.t.unit("uncapped.service", "max", 5, 1)
        self.t.unit("capped.service", 100, 5, 1)
        self.t.run()
        names = {n for _, n in self.t.metrics()}
        self.assertEqual(names, {"capped.service"})

    def test_only_services_are_scanned(self) -> None:
        self.t.unit("run-user.slice", 100, 5, 1)
        self.t.unit("x.scope", 100, 5, 1)
        self.t.unit("real.service", 100, 5, 1)
        self.t.run()
        self.assertEqual({n for _, n in self.t.metrics()}, {"real.service"})

    def test_a_unit_that_vanished_mid_scan_does_not_fail_the_run(self) -> None:
        d = self.t.unit("gone.service", 100, 5, 1)
        (d / "memory.events").unlink()
        self.t.unit("ok.service", 100, 5, 1)
        r = self.t.run()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual({n for _, n in self.t.metrics()}, {"ok.service"})

    def test_many_units_each_get_their_own_value(self) -> None:
        for i in range(5):
            self.t.unit(f"u{i}.service", 100 + i, 10 * i, i)
        self.t.run()
        m = self.t.metrics()
        for i in range(5):
            self.assertEqual(m[("fleet_unit_memory_high_events_total", f"u{i}.service")], str(10 * i))
        self.assertEqual(len(m), 15)

    def test_the_file_is_replaced_atomically_and_no_temp_is_left(self) -> None:
        self.t.unit("a.service", 100, 1, 1)
        self.t.run()
        first = (self.t.out / "unit-memory.prom").stat().st_ino
        (self.t.cg / "a.service" / "memory.events").write_text("high 99\n")
        self.t.run()
        # A rename gives the file a new inode; rewriting in place (cat >) keeps
        # it, and node_exporter could then read a half-written file.
        self.assertNotEqual((self.t.out / "unit-memory.prom").stat().st_ino, first)
        self.assertEqual(self.t.metrics()[("fleet_unit_memory_high_events_total", "a.service")], "99")
        self.assertEqual([p.name for p in self.t.out.iterdir()], ["unit-memory.prom"])

    def test_every_series_has_help_and_type(self) -> None:
        self.t.unit("a.service", 100, 1, 1)
        self.t.run()
        text = self.t.text()
        for name in (
            "fleet_unit_memory_high_events_total",
            "fleet_unit_memory_high_bytes",
            "fleet_unit_memory_current_bytes",
        ):
            self.assertIn(f"# HELP {name} ", text)
            self.assertIn(f"# TYPE {name} ", text)
        self.assertIn("# TYPE fleet_unit_memory_high_events_total counter", text)

    def test_the_output_is_world_readable_for_node_exporter(self) -> None:
        self.t.unit("a.service", 100, 1, 1)
        self.t.run()
        self.assertEqual((self.t.out / "unit-memory.prom").stat().st_mode & 0o777, 0o644)


class RoleTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.tasks = yaml.safe_load(TASKS.read_text(encoding="utf-8"))

    def task(self, name):
        (t,) = [t for t in self.tasks if t.get("name") == name]
        return t

    def test_the_script_is_installed_executable_next_to_its_units(self) -> None:
        loop = self.task("Install the unit memory throttle script and units")["loop"]
        by_src = {i["src"]: i for i in loop}
        self.assertEqual(by_src["unit-memory-throttle.sh"]["mode"], "0755")
        self.assertEqual(by_src["unit-memory-throttle.sh"]["dest"], "/usr/local/sbin/unit-memory-throttle")
        self.assertEqual(len(loop), 3)
        for item in loop:
            self.assertTrue((ROLE / "files" / item["src"]).is_file(), item["src"])

    def test_it_is_installed_on_every_guest_not_only_igpu_hosts(self) -> None:
        for name in (
            "Install the unit memory throttle script and units",
            "Enable the unit memory throttle metrics",
        ):
            self.assertNotIn("when", self.task(name), name)

    def test_the_timer_is_enabled_after_the_daemon_reload(self) -> None:
        names = [t.get("name") for t in self.tasks]
        self.assertLess(
            names.index("Reload systemd"),
            names.index("Enable the unit memory throttle metrics"),
        )

    def test_the_service_runs_the_installed_path(self) -> None:
        unit = (ROLE / "files/unit-memory-throttle.service").read_text()
        self.assertIn("ExecStart=/usr/local/sbin/unit-memory-throttle", unit)
        self.assertIn("Type=oneshot", unit)

    def test_the_output_directory_is_the_node_exporter_textfile_directory(self) -> None:
        defaults = (ROLE / "defaults/main.yml").read_text()
        self.assertIn("--collector.textfile.directory=/var/lib/prometheus/node-exporter", defaults)
        self.assertIn("/var/lib/prometheus/node-exporter", SCRIPT.read_text())


if __name__ == "__main__":
    raise SystemExit(unittest.main(verbosity=2))
