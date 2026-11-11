#!/usr/bin/env python3
"""patch-runner-config.py adds allowed pull policies and not pull_policy."""

from __future__ import annotations

import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = (
    ROOT
    / "collections/ansible_collections/fleet/debian_guest/roles/builder/files/patch-runner-config.py"
)

FIXTURE = """\
concurrent = 1

[[runners]]
  [runners.docker]
    memory = "12g"
    memory_swap = "12g"
    cpus = "3"
    privileged = false
    host = "unix:///run/gitlab-runner/podman.sock"

[runners.cache]
"""


class PatchRunnerConfigTests(unittest.TestCase):
    def test_adds_allowed_pull_policies_once(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "config.toml"
            path.write_text(FIXTURE)
            first = subprocess.run(
                ["python3", str(SCRIPT), str(path)],
                check=False,
                capture_output=True,
                text=True,
            )
            self.assertEqual(first.returncode, 0, first.stderr)
            self.assertEqual(first.stdout.strip(), "changed")
            text = path.read_text()
            keys = [
                line.split("=", 1)[0].strip()
                for line in text.splitlines()
                if "=" in line and not line.strip().startswith("#")
            ]
            self.assertIn("allowed_pull_policies", keys)
            self.assertNotIn("pull_policy", keys)
            self.assertIn(
                'allowed_pull_policies = ["always", "if-not-present"]',
                text,
            )
            second = subprocess.run(
                ["python3", str(SCRIPT), str(path)],
                check=False,
                capture_output=True,
                text=True,
            )
            self.assertEqual(second.returncode, 0, second.stderr)
            self.assertEqual(second.stdout, "")
            self.assertEqual(path.read_text(), text)

    def test_missing_docker_section_fails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "config.toml"
            path.write_text("concurrent = 1\n")
            result = subprocess.run(
                ["python3", str(SCRIPT), str(path)],
                check=False,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 1)
            self.assertIn("no [runners.docker] section", result.stderr)


if __name__ == "__main__":
    unittest.main()
