#!/usr/bin/env python3
"""patch-runner-config.py adds allowed pull policies and not pull_policy."""

from __future__ import annotations

import subprocess
import tempfile
import tomllib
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

    def test_indented_following_header_stays_in_docker(self) -> None:
        fixture = """\
[[runners]]
  name = "x"
  [runners.docker]
    image = "a"
    [runners.docker.tmpfs]
      "/tmp" = "rw"
  [runners.cache]
    MaxUploadedArchiveSize = 0
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "config.toml"
            path.write_text(fixture)
            result = subprocess.run(
                ["python3", str(SCRIPT), str(path)],
                check=False,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "changed")
            self.assertTrue(path.read_text().endswith("\n"))
            data = tomllib.loads(path.read_text())
            docker = data["runners"][0]["docker"]
            cache = data["runners"][0]["cache"]
            self.assertEqual(
                docker["allowed_pull_policies"],
                ["always", "if-not-present"],
            )
            self.assertEqual(docker["memory"], "12g")
            self.assertNotIn("pull_policy", docker)
            self.assertNotIn("allowed_pull_policies", cache)
            self.assertEqual(cache["MaxUploadedArchiveSize"], 0)
            self.assertEqual(docker["tmpfs"], {"/tmp": "rw"})

    def test_last_table_without_trailing_newline_stays_valid(self) -> None:
        fixture = '[[runners]]\n  [runners.docker]\n    image = "a"'
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "config.toml"
            path.write_text(fixture)
            self.assertFalse(fixture.endswith("\n"))
            first = subprocess.run(
                ["python3", str(SCRIPT), str(path)],
                check=False,
                capture_output=True,
                text=True,
            )
            self.assertEqual(first.returncode, 0, first.stderr)
            text = path.read_text()
            data = tomllib.loads(text)
            self.assertEqual(
                data["runners"][0]["docker"]["allowed_pull_policies"],
                ["always", "if-not-present"],
            )
            self.assertEqual(data["runners"][0]["docker"]["image"], "a")
            second = subprocess.run(
                ["python3", str(SCRIPT), str(path)],
                check=False,
                capture_output=True,
                text=True,
            )
            self.assertEqual(second.returncode, 0, second.stderr)
            self.assertEqual(second.stdout, "")
            self.assertEqual(path.read_text(), text)

    def test_every_docker_table_is_patched(self) -> None:
        fixture = """\
[[runners]]
  [runners.docker]
    image = "a"

[[runners]]
  [runners.docker]
    image = "b"
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "config.toml"
            path.write_text(fixture)
            result = subprocess.run(
                ["python3", str(SCRIPT), str(path)],
                check=False,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            data = tomllib.loads(path.read_text())
            for runner in data["runners"]:
                self.assertEqual(
                    runner["docker"]["allowed_pull_policies"],
                    ["always", "if-not-present"],
                )


if __name__ == "__main__":
    unittest.main()
