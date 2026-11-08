#!/usr/bin/env python3
"""Vikunja's connection cap must not exceed its PgBouncer session pool.

In session mode each Vikunja database connection holds a PgBouncer backend for
its whole life. If Vikunja may open more connections than `pool_size`, the extra
client waits at PgBouncer until `query_wait_timeout` and Vikunja exits (every 3
minutes on 2026-11-08). The two numbers live in different files, so this test
reads both.
"""

import re
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
POSTGRES = ROOT / "services" / "postgres.nix"
VIKUNJA = (
    ROOT
    / "collections/ansible_collections/fleet/debian_guest/roles/apps/tasks/vikunja.yml"
)


def pool_size(text: str) -> int:
    """pool_size of the `vikunja` PgBouncer database entry, session mode only."""
    m = re.search(r'"vikunja"\s*=\s*"([^"]*)"', text)
    if not m:
        raise AssertionError("no vikunja entry in the PgBouncer databases")
    entry = m.group(1)
    if "pool_mode=session" not in entry:
        raise AssertionError(f"vikunja is not a session pool: {entry!r}")
    size = re.search(r"\bpool_size=(\d+)", entry)
    if not size:
        raise AssertionError(f"vikunja has no explicit pool_size: {entry!r}")
    return int(size.group(1))


def vikunja_setting(text: str, key: str) -> int | None:
    m = re.search(rf"^\s*{key}:\s*(\d+)\s*$", text, re.MULTILINE)
    return int(m.group(1)) if m else None


class PoolTests(unittest.TestCase):
    def test_vikunja_caps_its_own_pool_at_pool_size(self) -> None:
        size = pool_size(POSTGRES.read_text(encoding="utf-8"))
        text = VIKUNJA.read_text(encoding="utf-8")
        open_conns = vikunja_setting(text, "maxopenconnections")
        idle_conns = vikunja_setting(text, "maxidleconnections")
        self.assertIsNotNone(open_conns, "maxopenconnections is not set; Vikunja defaults to 100")
        self.assertIsNotNone(idle_conns, "maxidleconnections is not set; Vikunja defaults to 50")
        self.assertLessEqual(open_conns, size)
        self.assertLessEqual(idle_conns, open_conns)

    def test_pool_size_parser_rejects_the_unsafe_shapes(self) -> None:
        for bad in (
            '"vikunja" = "host=127.0.0.1 port=5433";',
            '"vikunja" = "host=127.0.0.1 port=5433 pool_mode=session";',
            '"vikunja" = "host=127.0.0.1 port=5433 pool_size=3";',
            "no entry",
        ):
            with self.subTest(bad=bad), self.assertRaises(AssertionError):
                pool_size(bad)
        self.assertEqual(
            pool_size('"vikunja" = "host=x pool_mode=session pool_size=3 max_db_connections=3";'),
            3,
        )

    def test_a_missing_or_oversize_setting_is_caught(self) -> None:
        self.assertIsNone(vikunja_setting("database:\n  type: postgres\n", "maxopenconnections"))
        self.assertEqual(vikunja_setting("  maxopenconnections: 100\n", "maxopenconnections"), 100)
        self.assertEqual(vikunja_setting("# maxopenconnections: 3\n", "maxopenconnections"), None)


if __name__ == "__main__":
    sys.exit(unittest.main(verbosity=2))
