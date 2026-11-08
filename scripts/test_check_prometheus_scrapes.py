#!/usr/bin/env python3
"""Unit tests for check-prometheus-scrapes.py."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "check_prometheus_scrapes", ROOT / "scripts" / "check-prometheus-scrapes.py"
)
assert SPEC and SPEC.loader
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)

HOST_RELABEL = "    relabel_configs:\n      - target_label: host\n"


def job(name: str, *target_lists: list[str], relabel: bool = True) -> str:
    out = f"  - job_name: {name}\n"
    if relabel:
        out += HOST_RELABEL
    out += "    static_configs:\n"
    for targets in target_lists:
        out += f"      - targets: {json.dumps(targets)}\n"
    return out


def prom(*jobs: str) -> str:
    return "scrape_configs:\n" + "".join(jobs)


class HostOfTests(unittest.TestCase):
    def test_host_port(self) -> None:
        self.assertEqual(mod.host_of("gaming:9100"), "gaming")

    def test_bare_host(self) -> None:
        self.assertEqual(mod.host_of("gaming"), "gaming")

    def test_url(self) -> None:
        self.assertEqual(mod.host_of("https://immich.example/"), "immich.example")


class ScrapeHostTests(unittest.TestCase):
    def test_url_not_host_target(self) -> None:
        self.assertFalse(mod.is_scrape_host_target("https://x"))

    def test_host_target(self) -> None:
        self.assertTrue(mod.is_scrape_host_target("gaming:9100"))


class MainTests(unittest.TestCase):
    def run_checker(self, prom_text: str, hosts: list[str]) -> tuple[int, str]:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        prom_path = Path(tmp.name) / "prometheus.yml"
        hosts_path = Path(tmp.name) / "hosts.json"
        prom_path.write_text(prom_text)
        hosts_path.write_text(json.dumps(hosts))
        err = io.StringIO()
        with (
            mock.patch("sys.argv", ["check-prometheus-scrapes.py", str(prom_path), str(hosts_path)]),
            contextlib.redirect_stderr(err),
            contextlib.redirect_stdout(io.StringIO()),
        ):
            rc = mod.main()
        return rc, err.getvalue()

    def test_ok(self) -> None:
        rc, err = self.run_checker(prom(job("node", ["gaming:9100"])), ["gaming"])
        self.assertEqual((rc, err), (0, ""))

    def test_unknown_host_fails(self) -> None:
        rc, err = self.run_checker(prom(job("node", ["ghost:9100"])), ["gaming"])
        self.assertEqual(rc, 1)
        self.assertIn("node:ghost:9100", err)

    def test_zero_scrape_configs_fails(self) -> None:
        rc, err = self.run_checker("scrape_configs: []\n", ["gaming"])
        self.assertEqual(rc, 1)
        self.assertIn("zero scrape_configs", err)

    def test_missing_host_relabel_fails(self) -> None:
        rc, err = self.run_checker(
            prom(job("node", ["gaming:9100"], relabel=False)), ["gaming"]
        )
        self.assertEqual(rc, 1)
        self.assertIn("Missing relabel_configs host", err)
        self.assertIn("node", err)

    def test_blackbox_url_probe_is_exempt(self) -> None:
        text = prom(job("blackbox_http", ["https://x.example/"], relabel=False))
        rc, err = self.run_checker(text, ["gaming"])
        self.assertEqual((rc, err), (0, ""))

    def test_localhost_targets_are_exempt(self) -> None:
        text = prom(job("self", ["localhost:9090", "127.0.0.1:9093"]))
        rc, err = self.run_checker(text, ["gaming"])
        self.assertEqual((rc, err), (0, ""))

    def test_multiple_static_configs_are_all_checked(self) -> None:
        text = prom(job("node", ["gaming:9100"], ["ghost:9100"]))
        rc, err = self.run_checker(text, ["gaming"])
        self.assertEqual(rc, 1)
        self.assertIn("ghost:9100", err)

    def test_duplicate_unknown_target_reported_once(self) -> None:
        text = prom(job("node", ["ghost:9100", "ghost:9100"]))
        _, err = self.run_checker(text, ["gaming"])
        self.assertEqual(err.count("node:ghost:9100"), 1)

    def test_empty_targets_pass(self) -> None:
        rc, err = self.run_checker(prom(job("node", [])), ["gaming"])
        self.assertEqual((rc, err), (0, ""))

    def test_usage_error(self) -> None:
        err = io.StringIO()
        with (
            mock.patch("sys.argv", ["check-prometheus-scrapes.py"]),
            contextlib.redirect_stderr(err),
        ):
            self.assertEqual(mod.main(), 2)
        self.assertIn("usage:", err.getvalue())


class VectorParityTests(unittest.TestCase):
    def test_every_node_host_is_in_the_vector_job(self) -> None:
        by_job = {"node exporter": {"a", "b"}, "vector": {"a", "b"}}
        self.assertEqual(mod.vector_parity_problems(by_job), [])

    def test_a_node_host_missing_from_vector_is_named(self) -> None:
        by_job = {"node exporter": {"a", "b"}, "vector": {"a"}}
        problems = mod.vector_parity_problems(by_job)
        self.assertEqual(len(problems), 1)
        self.assertIn("b runs node_exporter", problems[0])

    def test_the_laptop_is_exempt_and_nothing_else_is(self) -> None:
        by_job = {"node exporter": {"a", "m3pro", "gaming"}, "vector": {"a"}}
        problems = mod.vector_parity_problems(by_job)
        self.assertEqual(len(problems), 1)
        self.assertIn("gaming", problems[0])

    def test_one_job_without_the_other_fails(self) -> None:
        self.assertEqual(
            mod.vector_parity_problems({"node exporter": {"a"}}),
            ["scrape job 'vector' is missing"],
        )
        self.assertEqual(
            mod.vector_parity_problems({"vector": {"a"}}),
            ["scrape job 'node exporter' is missing"],
        )

    def test_extra_vector_hosts_are_not_a_problem(self) -> None:
        by_job = {"node exporter": {"a"}, "vector": {"a", "b"}}
        self.assertEqual(mod.vector_parity_problems(by_job), [])

    def test_main_fails_on_drift(self) -> None:
        text = prom(job("node exporter", ["a:9100", "b:9100"]), job("vector", ["a:9598"]))
        rc, err = MainTests.run_checker(MainTests(), text, ["a", "b"])
        self.assertEqual(rc, 1)
        self.assertIn("b runs node_exporter", err)

    def test_the_committed_config_has_both_jobs_and_a_live_exemption(self) -> None:
        # Not vacuous: both jobs must exist, and the exempt host must still be
        # a node_exporter target (a stale exemption hides a real gap later).
        import yaml

        path = ROOT / "collections/ansible_collections/fleet/debian_guest/roles/observability/files/prometheus.yml"
        by_job = mod.job_hosts(yaml.safe_load(path.read_text())["scrape_configs"])
        self.assertTrue(by_job["node exporter"], "no node exporter targets")
        self.assertTrue(by_job["vector"], "no vector targets")
        self.assertEqual(mod.vector_parity_problems(by_job), [])
        self.assertTrue(mod.VECTOR_EXEMPT <= by_job["node exporter"])


class PromtoolResolverTests(unittest.TestCase):
    """resolve_promtool lives once, in nix-common.sh, and both checkers use it."""

    NIX_COMMON = ROOT / "scripts" / "nix-common.sh"
    CHECKERS = (ROOT / "scripts" / "check-obs-config.sh", ROOT / "scripts" / "check-prometheus-rules.sh")

    def stub(self, name: str, body: str) -> str:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        exe = Path(tmp.name) / name
        exe.write_text(f"#!/bin/sh\n{body}\n")
        exe.chmod(0o755)
        return tmp.name

    def resolve(self, path_dirs: list[str], nix: str) -> subprocess.CompletedProcess[str]:
        # Hermetic: PATH holds only the dirs given, bash is resolved up front,
        # and NIX is a stub, so a promtool installed on this machine cannot leak in.
        bash = shutil.which("bash")
        self.assertIsNotNone(bash)
        env = {"PATH": os.pathsep.join(path_dirs), "NIX": nix, "HOME": "/nonexistent"}
        return subprocess.run(
            [bash, "-c", f"source {self.NIX_COMMON}; resolve_promtool"],
            capture_output=True, text=True, env=env, check=False,
        )

    def test_promtool_on_path_wins(self) -> None:
        bindir = self.stub("promtool", "exit 0")
        nix = self.stub("nix", "exit 1") + "/nix"
        got = self.resolve([bindir], nix)
        self.assertEqual((got.returncode, got.stdout.strip()), (0, f"{bindir}/promtool"))

    def test_without_promtool_it_builds_and_prints_the_store_path(self) -> None:
        nix = self.stub("nix", 'echo "/nix/store/fake-prometheus-cli"') + "/nix"
        got = self.resolve([self.stub("other", "exit 0")], nix)
        self.assertEqual((got.returncode, got.stdout), (0, "/nix/store/fake-prometheus-cli/bin/promtool"))

    def test_without_promtool_and_a_failing_build_it_fails(self) -> None:
        nix = self.stub("nix", "exit 1") + "/nix"
        got = self.resolve([self.stub("other", "exit 0")], nix)
        self.assertNotEqual(got.returncode, 0)
        self.assertEqual(got.stdout, "")

    def test_the_helper_is_defined_once_and_both_checkers_use_it(self) -> None:
        self.assertEqual(self.NIX_COMMON.read_text().count("resolve_promtool() {"), 1)
        for script in self.CHECKERS:
            text = script.read_text()
            with self.subTest(script=script.name):
                self.assertNotIn("resolve_promtool() {", text)
                # The `# shellcheck source=` comment alone must not satisfy this.
                self.assertRegex(text, r'(?m)^\s*source "\$ROOT/scripts/nix-common\.sh"$')
                self.assertRegex(text, r"(?m)^\s*(if ! )?promtool=\$\(resolve_promtool\)|resolve_promtool\) \|\|")

    def test_no_dead_old_promtool_fallback(self) -> None:
        # ci-tools pins promtool 3.x, which has --syntax-only; the sed-rewrite
        # branch for an older promtool could never run.
        text = self.CHECKERS[0].read_text()
        self.assertIn("check config --syntax-only", text)
        self.assertNotIn("Older promtool", text)
        self.assertNotIn("sed -i", text)


class ApplyHandlerTests(unittest.TestCase):
    """Config and rules are single-file bind mounts; `copy` swaps the inode, so
    /-/reload would re-read the old file. The role must restart the unit."""

    ROLE = ROOT / "collections/ansible_collections/fleet/debian_guest/roles/observability"

    def test_config_changes_restart_prometheus(self) -> None:
        tasks = (self.ROLE / "tasks/main.yml").read_text(encoding="utf-8")
        handlers = (self.ROLE / "handlers/main.yml").read_text(encoding="utf-8")
        self.assertIn("notify: Restart Prometheus", tasks)
        self.assertIn("- name: Restart Prometheus", handlers)
        self.assertNotIn("url: http://127.0.0.1:9090/-/reload", handlers)
        self.assertNotIn("notify: Reload Prometheus", tasks)

    def test_prometheus_does_not_enable_the_lifecycle_api(self) -> None:
        # /-/reload re-reads a stale bind mount, so the flag would only offer a
        # reload that lies. The command list must exist for the test to bite.
        defaults = (self.ROLE / "defaults/main.yml").read_text(encoding="utf-8")
        self.assertIn("--web.listen-address=:9090", defaults)
        self.assertNotIn("--web.enable-lifecycle", defaults)


class RestartHandlerReloadTests(unittest.TestCase):
    """A restart without daemon_reload keeps running the old ExecStart, so a
    template change to a unit (the systemd exporter flag) silently did not
    apply. Handlers for units this collection templates must reload first."""

    ROLES = ("monitoring", "observability", "registry_cache")

    def test_restart_handlers_reload_systemd(self) -> None:
        import yaml

        seen = 0
        for role in self.ROLES:
            path = (
                ROOT
                / "collections/ansible_collections/fleet/debian_guest/roles"
                / role
                / "handlers/main.yml"
            )
            for handler in yaml.safe_load(path.read_text(encoding="utf-8")) or []:
                args = handler.get("ansible.builtin.systemd") or {}
                if args.get("state") != "restarted":
                    continue
                seen += 1
                self.assertTrue(
                    args.get("daemon_reload"),
                    f"{role}: handler '{handler['name']}' restarts without daemon_reload",
                )
        self.assertGreater(seen, 8)


if __name__ == "__main__":
    raise SystemExit(unittest.main(verbosity=2))
