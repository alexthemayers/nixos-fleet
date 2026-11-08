#!/usr/bin/env python3
"""Tests for scripts/postgres-collation-metric.sh with a fake psql.

The script is the only thing standing between a glibc bump and silently
mis-ordered text indexes, so these check the failure paths publish nothing.
"""

import os
import re
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "postgres-collation-metric.sh"


def fake_psql(directory: Path, stdout: str, rc: int = 0) -> Path:
    path = directory / "psql"
    path.write_text(f"#!/usr/bin/env bash\ncat <<'EOF'\n{stdout}EOF\nexit {rc}\n")
    path.chmod(path.stat().st_mode | stat.S_IXUSR)
    return path


class CollationMetricTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self._tmp.name)
        self.prom = self.dir / "prom"
        self.prom.mkdir()
        self.out = self.prom / "pg_collation.prom"

    def tearDown(self):
        self._tmp.cleanup()

    def run_script(self, psql: Path) -> subprocess.CompletedProcess:
        env = dict(os.environ, PSQL=str(psql), PROM_DIR=str(self.prom))
        return subprocess.run(
            ["bash", str(SCRIPT)], env=env, capture_output=True, text=True
        )

    def test_mismatch_and_clean_are_distinguished(self):
        res = self.run_script(fake_psql(self.dir, "gitlab|1\nkeycloak|0\n"))
        self.assertEqual(res.returncode, 0, res.stderr)
        text = self.out.read_text()
        self.assertIn('pg_database_collation_mismatch{datname="gitlab"} 1', text)
        self.assertIn('pg_database_collation_mismatch{datname="keycloak"} 0', text)
        self.assertRegex(text, r"(?m)^pg_collation_check_timestamp_seconds \d+$")

    def test_no_temp_files_left_behind(self):
        self.run_script(fake_psql(self.dir, "gitlab|0\n"))
        self.assertEqual([p.name for p in self.prom.iterdir()], ["pg_collation.prom"])

    def test_psql_failure_keeps_old_file_and_fails(self):
        self.out.write_text("old\n")
        res = self.run_script(fake_psql(self.dir, "", rc=2))
        self.assertNotEqual(res.returncode, 0)
        self.assertEqual(self.out.read_text(), "old\n")
        self.assertEqual([p.name for p in self.prom.iterdir()], ["pg_collation.prom"])

    def test_psql_failing_after_partial_output_publishes_nothing(self):
        # Distinct from the empty case: the exit code alone must fail the run.
        self.out.write_text("old\n")
        res = self.run_script(fake_psql(self.dir, "gitlab|0\n", rc=2))
        self.assertNotEqual(res.returncode, 0)
        self.assertEqual(self.out.read_text(), "old\n")

    def test_empty_result_is_not_an_all_clear(self):
        self.out.write_text("old\n")
        res = self.run_script(fake_psql(self.dir, ""))
        self.assertNotEqual(res.returncode, 0)
        self.assertEqual(self.out.read_text(), "old\n")

    def test_query_checks_actual_version_and_skips_template0(self):
        text = SCRIPT.read_text()
        self.assertIn("pg_database_collation_actual_version(oid)", text)
        self.assertIn("datallowconn", text)
        self.assertTrue(re.search(r"is distinct from", text))


if __name__ == "__main__":
    unittest.main()
