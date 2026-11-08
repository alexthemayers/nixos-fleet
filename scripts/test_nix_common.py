#!/usr/bin/env python3
"""Tests for nix_bin in scripts/nix-common.sh.

A missing Nix used to make `NIX=$(nix_bin)` exit silently under `set -e`.
These run bash against a temporary PATH, so they hold on hosts that do have Nix
(the CI image does). FLEET_NIX_BIN_CANDIDATES replaces the default paths.
"""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
COMMON = ROOT / "scripts/nix-common.sh"
BASH = shutil.which("bash")


def fake_exe(path: Path, executable=True):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("#!/bin/sh\nexit 0\n")
    path.chmod(0o755 if executable else 0o644)
    return path


class NixBinTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.empty_path = self.tmp / "emptybin"
        self.empty_path.mkdir()

    def run_bash(self, script, path, candidates, env_extra=None):
        env = {"PATH": str(path), "FLEET_NIX_BIN_CANDIDATES": candidates}
        env.update(env_extra or {})
        return subprocess.run(
            [BASH, "-c", script], env=env, capture_output=True, text=True, timeout=30, check=False
        )

    def nix_bin(self, path, candidates):
        return self.run_bash(f'source "{COMMON}"; nix_bin', path, candidates)

    def test_missing_nix_fails_with_a_message(self):
        r = self.nix_bin(self.empty_path, "/nonexistent/a /nonexistent/b")
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(r.stdout, "")
        self.assertIn("error: nix not found", r.stderr)
        self.assertIn("/nonexistent/a", r.stderr)

    def test_missing_nix_stops_a_set_e_caller_with_the_message(self):
        script = f'set -euo pipefail; source "{COMMON}"; NIX=$(nix_bin); echo reached'
        r = self.run_bash(script, self.empty_path, "/nonexistent/a")
        self.assertNotEqual(r.returncode, 0)
        self.assertNotIn("reached", r.stdout)
        self.assertIn("nix not found", r.stderr)

    def test_executable_candidate_is_returned(self):
        nix = fake_exe(self.tmp / "profile/bin/nix")
        r = self.nix_bin(self.empty_path, f"/nonexistent/a {nix}")
        self.assertEqual((r.returncode, r.stdout, r.stderr), (0, str(nix), ""))

    def test_candidate_wins_over_a_wrapper_on_path(self):
        real = fake_exe(self.tmp / "profile/bin/nix")
        fake_exe(self.tmp / "wrapperbin/nix")
        r = self.nix_bin(self.tmp / "wrapperbin", str(real))
        self.assertEqual(r.stdout, str(real))

    def test_non_executable_candidate_is_skipped(self):
        bad = fake_exe(self.tmp / "profile/bin/nix", executable=False)
        r = self.nix_bin(self.empty_path, str(bad))
        self.assertNotEqual(r.returncode, 0)

    def test_path_is_the_fallback(self):
        on_path = fake_exe(self.tmp / "pathbin/nix")
        r = self.nix_bin(self.tmp / "pathbin", "/nonexistent/a")
        # `command -v` ends with a newline; callers capture with $(...).
        self.assertEqual((r.returncode, r.stdout.strip()), (0, str(on_path)))

    def test_default_candidates_are_unchanged(self):
        text = COMMON.read_text()
        self.assertIn("/run/current-system/sw/bin/nix /nix/var/nix/profiles/default/bin/nix", text)

    def test_callers_get_the_message(self):
        # deploy-host.sh and nix-develop.sh call NIX=$(nix_bin) under set -e.
        dirname = shutil.which("dirname")
        bindir = self.tmp / "toolbin"
        bindir.mkdir()
        os.symlink(dirname, bindir / "dirname")
        for script in ("scripts/nix-develop.sh", "scripts/deploy-host.sh"):
            r = subprocess.run(
                [BASH, str(ROOT / script), "x"],
                env={"PATH": str(bindir), "FLEET_NIX_BIN_CANDIDATES": "/nonexistent/a"},
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            self.assertNotEqual(r.returncode, 0, script)
            self.assertIn("nix not found", r.stderr, script)


if __name__ == "__main__":
    unittest.main()
