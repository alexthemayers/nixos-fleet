#!/usr/bin/env python3
"""Tests for ansible/roles/monitoring/files/truenas-zpool-metrics.py.

The collector runs `qm guest exec` on the hypervisor. These tests point QM at a
stub script, so every way the query can go wrong is exercised without a
TrueNAS VM. The property that matters most: a failed or malformed query must
never produce pool series (an unreachable NAS must not read as healthy).
"""

import importlib.util
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "ansible/roles/monitoring/files/truenas-zpool-metrics.py"

HEALTHY = (
    "boot-pool\tONLINE\t33285996544\t12992276480\t20293720064\n"
    "hdd\tONLINE\t25960000000000\t22760000000000\t3200000000000\n"
    "ssd\tONLINE\t996432412672\t228724482048\t767707930624\n"
)


def load_module():
    spec = importlib.util.spec_from_file_location("truenas_zpool_metrics", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def stub_qm(directory: Path, *, stdout: str, status: int = 0, stderr: str = "") -> Path:
    """An executable that prints `stdout` the way qm does."""
    path = directory / "qm"
    path.write_text(
        "#!/bin/sh\n"
        f"cat <<'STDOUT_EOF'\n{stdout}\nSTDOUT_EOF\n"
        f"printf '%s' {json.dumps(stderr)} >&2\n"
        f"exit {status}\n"
    )
    path.chmod(path.stat().st_mode | stat.S_IXUSR)
    return path


def guest_reply(out_data=None, exitcode=0, exited=1) -> str:
    reply = {"exitcode": exitcode, "exited": exited}
    if out_data is not None:
        reply["out-data"] = out_data
    return json.dumps(reply)


class CollectorRun:
    """Run the script as systemd would and return the textfile it wrote."""

    def __init__(self, test: unittest.TestCase):
        self.tmp = tempfile.TemporaryDirectory()
        test.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name)
        self.out = self.dir / "textfile"

    def run(self, qm: Path, **env) -> subprocess.CompletedProcess:
        full_env = {
            "PATH": os.environ["PATH"],
            "QM": str(qm),
            "FLEET_TEXTFILE_DIR": str(self.out),
            **env,
        }
        return subprocess.run(
            [sys.executable, str(SCRIPT)], env=full_env, capture_output=True, text=True, check=False
        )

    def text(self) -> str:
        return (self.out / "truenas-zpool.prom").read_text()


def samples(text: str) -> dict[str, float]:
    """metric{labels} -> value for every sample line."""
    found = {}
    for line in text.splitlines():
        if line and not line.startswith("#"):
            name, value = line.rsplit(" ", 1)
            found[name] = float(value)
    return found


def state(text: str, pool: str) -> list[str]:
    """The states set to 1 for a pool."""
    return [
        m.group(1)
        for m in re.finditer(
            rf'truenas_zpool_state\{{pool="{re.escape(pool)}",state="(\w+)"\}} 1\b', text
        )
    ]


class ParseTests(unittest.TestCase):
    def setUp(self):
        self.mod = load_module()

    def test_parses_a_healthy_list(self):
        pools = self.mod.parse_pools(HEALTHY)
        self.assertEqual(sorted(pools), ["boot-pool", "hdd", "ssd"])
        self.assertEqual(pools["hdd"]["state"], "online")
        self.assertEqual(pools["ssd"]["allocated"], 228724482048)

    def test_empty_output_is_no_pools_not_an_error(self):
        self.assertEqual(self.mod.parse_pools(""), {})

    def test_unknown_health_word_is_not_online(self):
        pools = self.mod.parse_pools("tank\tRESILVERING\t10\t5\t5\n")
        self.assertEqual(pools["tank"]["state"], "unknown")

    def test_health_is_case_folded(self):
        self.assertEqual(self.mod.parse_pools("t\tDEGRADED\t10\t5\t5\n")["t"]["state"], "degraded")

    def test_short_line_is_an_error_not_skipped(self):
        # Skipping it would leave a pool out and read as healthy.
        with self.assertRaises(self.mod.QueryError):
            self.mod.parse_pools(HEALTHY + "broken\tONLINE\n")

    def test_non_numeric_size_is_an_error(self):
        with self.assertRaises(self.mod.QueryError):
            self.mod.parse_pools("t\tONLINE\t1.5T\t1\t1\n")


class RenderTests(unittest.TestCase):
    def setUp(self):
        self.mod = load_module()

    def test_failed_query_publishes_no_pool_series(self):
        text = self.mod.render(None, 1000)
        self.assertEqual(
            samples(text),
            {"truenas_zpool_query_success": 0.0, "truenas_zpool_query_timestamp_seconds": 1000.0},
        )

    def test_every_pool_has_every_state_series_exactly_one_set(self):
        text = self.mod.render(self.mod.parse_pools(HEALTHY), 1000)
        for pool in ("boot-pool", "hdd", "ssd"):
            rows = re.findall(rf'truenas_zpool_state\{{pool="{pool}",state="(\w+)"\}} (\d)', text)
            self.assertEqual({s for s, _ in rows}, set(self.mod.STATES))
            self.assertEqual([s for s, v in rows if v == "1"], ["online"])

    def test_expected_pool_absent_from_the_list_is_missing(self):
        text = self.mod.render(self.mod.parse_pools(HEALTHY.replace("ssd\t", "x\t")), 1000)
        self.assertEqual(state(text, "ssd"), ["missing"])
        self.assertNotIn('truenas_zpool_size_bytes{pool="ssd"}', text)

    def test_no_pools_at_all_marks_every_expected_pool_missing(self):
        text = self.mod.render({}, 1000)
        for pool in self.mod.EXPECTED_POOLS:
            self.assertEqual(state(text, pool), ["missing"])

    def test_unexpected_pool_is_reported_too(self):
        text = self.mod.render(self.mod.parse_pools(HEALTHY + "new\tFAULTED\t10\t5\t5\n"), 1000)
        self.assertEqual(state(text, "new"), ["faulted"])

    def test_query_success_is_one_on_success(self):
        text = self.mod.render(self.mod.parse_pools(HEALTHY), 1000)
        self.assertEqual(samples(text)["truenas_zpool_query_success"], 1.0)


class EndToEndTests(unittest.TestCase):
    def test_healthy_pools(self):
        run = CollectorRun(self)
        qm = stub_qm(run.dir, stdout=guest_reply(HEALTHY))
        result = run.run(qm)
        self.assertEqual(result.returncode, 0, result.stderr)
        text = run.text()
        for pool in ("boot-pool", "hdd", "ssd"):
            self.assertEqual(state(text, pool), ["online"])
        self.assertEqual(samples(text)["truenas_zpool_query_success"], 1.0)
        self.assertEqual(samples(text)['truenas_zpool_size_bytes{pool="hdd"}'], 25960000000000.0)

    def test_degraded_pool_is_reported_degraded(self):
        run = CollectorRun(self)
        qm = stub_qm(run.dir, stdout=guest_reply(HEALTHY.replace("hdd\tONLINE", "hdd\tDEGRADED")))
        run.run(qm)
        self.assertEqual(state(run.text(), "hdd"), ["degraded"])
        self.assertEqual(state(run.text(), "ssd"), ["online"])

    def test_output_is_world_readable_and_leaves_no_temp_file(self):
        run = CollectorRun(self)
        run.run(stub_qm(run.dir, stdout=guest_reply(HEALTHY)))
        self.assertEqual(sorted(p.name for p in run.out.iterdir()), ["truenas-zpool.prom"])
        mode = stat.S_IMODE((run.out / "truenas-zpool.prom").stat().st_mode)
        self.assertEqual(mode, 0o644)

    def assert_query_failed(self, run: CollectorRun, result):
        # A failed query is data, not a unit failure, and it must not leave
        # pool series behind.
        self.assertEqual(result.returncode, 0, result.stderr)
        text = run.text()
        self.assertEqual(samples(text)["truenas_zpool_query_success"], 0.0)
        self.assertNotIn("truenas_zpool_state", text)

    def test_vm_not_running(self):
        run = CollectorRun(self)
        qm = stub_qm(run.dir, stdout="", status=2, stderr="VM 100 is not running")
        self.assert_query_failed(run, run.run(qm))

    def test_qm_nonzero_exit_wins_over_a_healthy_looking_reply(self):
        # qm printed a good reply and still exited non-zero: do not trust it.
        run = CollectorRun(self)
        qm = stub_qm(run.dir, stdout=guest_reply(HEALTHY), status=2)
        self.assert_query_failed(run, run.run(qm))

    def test_guest_command_failed(self):
        run = CollectorRun(self)
        qm = stub_qm(run.dir, stdout=guest_reply("", exitcode=1))
        self.assert_query_failed(run, run.run(qm))

    def test_guest_command_not_finished(self):
        run = CollectorRun(self)
        qm = stub_qm(run.dir, stdout=guest_reply(HEALTHY, exited=0))
        self.assert_query_failed(run, run.run(qm))

    def test_guest_returned_no_output_field(self):
        run = CollectorRun(self)
        self.assert_query_failed(run, run.run(stub_qm(run.dir, stdout=guest_reply(None))))

    def test_qm_printed_garbage(self):
        run = CollectorRun(self)
        self.assert_query_failed(run, run.run(stub_qm(run.dir, stdout="not json")))

    def test_qm_not_installed(self):
        run = CollectorRun(self)
        self.assert_query_failed(run, run.run(run.dir / "does-not-exist"))

    def test_partial_output_fails_instead_of_looking_healthy(self):
        run = CollectorRun(self)
        qm = stub_qm(run.dir, stdout=guest_reply(HEALTHY + "hdd2\tONLINE\n"))
        self.assert_query_failed(run, run.run(qm))

    def test_failure_replaces_an_earlier_healthy_file(self):
        run = CollectorRun(self)
        run.run(stub_qm(run.dir, stdout=guest_reply(HEALTHY)))
        self.assertIn("truenas_zpool_state", run.text())
        run.run(stub_qm(run.dir, stdout="", status=2))
        self.assertNotIn("truenas_zpool_state", run.text())

    def test_unwritable_directory_exits_nonzero(self):
        run = CollectorRun(self)
        blocker = run.dir / "file"
        blocker.write_text("")
        qm = stub_qm(run.dir, stdout=guest_reply(HEALTHY))
        result = run.run(qm, FLEET_TEXTFILE_DIR=str(blocker / "sub"))
        self.assertEqual(result.returncode, 1)


class WiringTests(unittest.TestCase):
    """The collector only protects anything if the role installs and starts it."""

    ROLE = ROOT / "ansible/roles/monitoring"

    def test_role_installs_and_starts_the_collector(self):
        tasks = (self.ROLE / "tasks/main.yml").read_text()
        for needle in (
            "src: truenas-zpool-metrics.py",
            "dest: /usr/local/bin/truenas-zpool-metrics.py",
            "src: truenas-zpool-metrics.service",
            "src: truenas-zpool-metrics.timer",
            "name: truenas-zpool-metrics.timer",
        ):
            self.assertIn(needle, tasks)
        for name in ("py", "service", "timer"):
            self.assertTrue((self.ROLE / f"files/truenas-zpool-metrics.{name}").is_file())

    def test_script_is_executable_and_service_runs_it(self):
        self.assertTrue(os.access(SCRIPT, os.X_OK))
        service = (self.ROLE / "files/truenas-zpool-metrics.service").read_text()
        self.assertRegex(service, r"(?m)^ExecStart=/usr/local/bin/truenas-zpool-metrics\.py$")
        self.assertRegex(service, r"(?m)^Type=oneshot$")

    def test_alerts_reference_series_the_script_emits(self):
        rules = (
            ROOT
            / "collections/ansible_collections/fleet/debian_guest/roles/observability/files/rules.yaml"
        ).read_text()
        emitted = SCRIPT.read_text()
        for metric in re.findall(r"truenas_zpool_\w+", rules):
            self.assertIn(metric, emitted, f"alert uses {metric} but the collector never emits it")


if __name__ == "__main__":
    unittest.main()
