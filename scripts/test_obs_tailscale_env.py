#!/usr/bin/env python3
"""Guard the Tailscale exporter env file (roles/observability/tasks/main.yml).

`podman --env-file` keeps quote characters in values; a systemd EnvironmentFile
strips them. The sops blob is written systemd-style, so a verbatim copy sent
"<id>" and "<secret>" to Tailscale and every start after the file changed got
401 "API token invalid" (2026-11-08). The role strips quotes on write and fails
the deploy if one is left. CI cannot decrypt the secret, so this pins the two
tasks that keep that true. docs/services/proxmox-observability-debian.md
"""

import re
import sys
import unittest
from pathlib import Path

try:
    import yaml
except ImportError:
    sys.exit("test_obs_tailscale_env.py needs PyYAML (python3-yaml)")

ROOT = Path(__file__).resolve().parents[1]
TASKS = (
    ROOT
    / "collections/ansible_collections/fleet/debian_guest/roles/observability/tasks/main.yml"
)
DEFAULTS = (
    ROOT
    / "collections/ansible_collections/fleet/debian_guest/roles/observability/defaults/main.yml"
)
ENV = "/etc/observability/tailscale-exporter.env"


def task_writing(tasks, dest):
    found = [
        t
        for t in tasks
        if any(
            isinstance(v, dict) and v.get("dest") == dest
            for v in t.values()
        )
    ]
    return found


class TailscaleEnvTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.tasks = yaml.safe_load(TASKS.read_text(encoding="utf-8"))

    def test_the_unit_still_reads_the_file_with_podman_env_file(self) -> None:
        # If the unit stops using podman --env-file, quoting is no longer a
        # hazard and this guard should be deleted with the unit change.
        defaults = yaml.safe_load(DEFAULTS.read_text(encoding="utf-8"))
        units = {u["name"]: u for u in defaults["debian_guest_obs_units"]}
        self.assertEqual(units["tailscale-exporter"].get("env_file"), ENV)

    def test_exactly_one_task_writes_the_file(self) -> None:
        self.assertEqual(len(task_writing(self.tasks, ENV)), 1)

    def test_the_write_strips_both_quote_characters(self) -> None:
        (task,) = task_writing(self.tasks, ENV)
        content = task["ansible.builtin.copy"]["content"]
        self.assertIn("debian_guest_secrets.tailscale.exporter_env", content)
        self.assertIn("""replace('"', '')""", content)
        self.assertIn("""replace("'", '')""", content)

    def test_the_deploy_fails_when_a_quote_is_left(self) -> None:
        checks = [
            t
            for t in self.tasks
            if ENV in str(t.get("ansible.builtin.command", ""))
            and "grep" in str(t.get("ansible.builtin.command", ""))
        ]
        self.assertEqual(len(checks), 1)
        (check,) = checks
        self.assertFalse(check.get("changed_when", True))
        # grep: 0 = a quote matched, 1 = clean, 2 = unreadable. Only 1 passes.
        self.assertRegex(str(check["failed_when"]), r"\.rc\s*!=\s*1\b")
        self.assertRegex(check["ansible.builtin.command"], r"""\[\\?"\\?'\]""")

    def test_the_check_runs_after_the_write(self) -> None:
        names = [t.get("name", "") for t in self.tasks]
        write = names.index("Install the Tailscale exporter environment")
        check = names.index("Check the Tailscale exporter environment has no quoted values")
        self.assertEqual(check, write + 1)


class QuoteGrepTests(unittest.TestCase):
    """The check's pattern, run for real against files."""

    def run_check(self, text: str) -> int:
        import shlex
        import subprocess
        import tempfile

        tasks = yaml.safe_load(TASKS.read_text(encoding="utf-8"))
        cmd = next(
            t["ansible.builtin.command"]
            for t in tasks
            if ENV in str(t.get("ansible.builtin.command", ""))
        )
        with tempfile.NamedTemporaryFile("w", suffix=".env", delete=False) as f:
            f.write(text)
        argv = [a if a != ENV else f.name for a in shlex.split(cmd)]
        try:
            return subprocess.run(argv, capture_output=True).returncode
        finally:
            Path(f.name).unlink()

    def test_clean_file_passes_with_rc_1(self) -> None:
        self.assertEqual(self.run_check("A=abc\nB=def-ghi\n"), 1)

    def test_double_quoted_value_is_caught(self) -> None:
        self.assertEqual(self.run_check('A="abc"\n'), 0)

    def test_single_quoted_value_is_caught(self) -> None:
        self.assertEqual(self.run_check("A='abc'\n"), 0)

    def test_a_quote_in_the_middle_is_caught(self) -> None:
        self.assertEqual(self.run_check("A=ab'c\n"), 0)

    def test_empty_file_is_not_a_failure_of_the_pattern(self) -> None:
        # rc 1: the pattern matches nothing. An empty file is the role's other
        # problem (copy writes the blob); the check is only about quotes.
        self.assertEqual(self.run_check(""), 1)


if __name__ == "__main__":
    raise SystemExit(unittest.main(verbosity=2))
