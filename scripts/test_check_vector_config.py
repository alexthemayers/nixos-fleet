#!/usr/bin/env python3
"""Unit tests for check-vector-config.py drift detection (no nix, no ansible)."""

from __future__ import annotations

import copy
import importlib.util
import json
import os
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "check_vector_config", ROOT / "scripts" / "check-vector-config.py"
)
assert SPEC and SPEC.loader
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)

VRL = 'host_name = "@host@"\n. = {"host": host_name}\n'
SINK = {
    "type": "loki",
    "labels": {"host": "{{ host }}"},
    "buffer": {"type": "disk", "max_size": 268435488, "when_full": "block"},
}


def good_config(host: str = "gaming") -> dict:
    return {
        "sources": {"journald": {"type": "journald"}},
        "transforms": {
            "journal_remap": {"type": "remap", "source": VRL.replace("@host@", host)}
        },
        "sinks": {
            "loki": {**SINK, "inputs": ["journal_remap"], "endpoint": "http://loki:3100"},
            "prometheus_exporter": {"type": "prometheus_exporter", "address": "0.0.0.0:9598"},
        },
    }


class DriftTests(unittest.TestCase):
    def drift(self, cfg: dict, host: str = "gaming") -> list[str]:
        return mod.drift("t", cfg, host, VRL, SINK)

    def test_clean(self) -> None:
        self.assertEqual(self.drift(good_config()), [])

    def test_extra_inputs_are_allowed(self) -> None:
        cfg = good_config()
        cfg["sinks"]["loki"]["inputs"].append("postgres_remap")
        self.assertEqual(self.drift(cfg), [])

    def test_vrl_drift(self) -> None:
        cfg = good_config()
        cfg["transforms"]["journal_remap"]["source"] += ".extra = 1\n"
        self.assertTrue(any("journal_remap.source differs" in p for p in self.drift(cfg)))

    def test_wrong_host_substitution(self) -> None:
        cfg = good_config("other")
        self.assertTrue(any("journal_remap.source differs" in p for p in self.drift(cfg)))

    def test_missing_remap(self) -> None:
        cfg = good_config()
        del cfg["transforms"]
        self.assertTrue(any("no transforms.journal_remap.source" in p for p in self.drift(cfg)))

    def test_sink_label_drift(self) -> None:
        cfg = good_config()
        cfg["sinks"]["loki"]["labels"] = {"host": "{{ host }}", "extra": "x"}
        self.assertTrue(any("sinks.loki differs" in p for p in self.drift(cfg)))

    def test_sink_buffer_drift(self) -> None:
        cfg = good_config()
        cfg["sinks"]["loki"]["buffer"] = {"type": "memory"}
        self.assertTrue(any("sinks.loki differs" in p for p in self.drift(cfg)))

    def test_missing_endpoint(self) -> None:
        cfg = good_config()
        del cfg["sinks"]["loki"]["endpoint"]
        self.assertTrue(any("endpoint missing" in p for p in self.drift(cfg)))

    def test_exporter_address(self) -> None:
        cfg = good_config()
        cfg["sinks"]["prometheus_exporter"]["address"] = "127.0.0.1:9598"
        self.assertTrue(any("9598" in p for p in self.drift(cfg)))

    def test_missing_journald(self) -> None:
        cfg = good_config()
        cfg["sources"] = {}
        self.assertTrue(any("no journald source" in p for p in self.drift(cfg)))

    def test_input_config_is_not_mutated(self) -> None:
        cfg = good_config()
        before = copy.deepcopy(cfg)
        self.drift(cfg)
        self.assertEqual(cfg, before)


class SharedFilesTests(unittest.TestCase):
    def test_vrl_has_host_placeholder(self) -> None:
        self.assertIn("@host@", (mod.SHARED / "journal-remap.vrl").read_text())

    def test_sink_json_is_a_loki_sink(self) -> None:
        sink = json.loads((mod.SHARED / "loki-sink.json").read_text())
        self.assertEqual(sink["type"], "loki")
        self.assertEqual(
            sorted(sink["labels"]),
            ["host", "job", "service", "syslog_facility", "syslog_id"],
        )
        self.assertEqual(sink["buffer"]["when_full"], "block")
        for key in mod.SINK_LOCAL_KEYS:
            self.assertNotIn(key, sink)


class ConfigDirDefaultTests(unittest.TestCase):
    def problems(self, value: str, depth: str = "a/b") -> list[str]:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "config/vector").mkdir(parents=True)
            defaults = root / "defaults.yml"
            defaults.write_text(f'cfg_dir: "{value}"\n')
            playbook = root / depth
            playbook.mkdir(parents=True)
            return mod.default_path_problems(
                ((defaults, "cfg_dir", playbook),), root / "config/vector"
            )

    def test_repo_defaults_resolve_to_shared(self) -> None:
        self.assertEqual(mod.default_path_problems(mod.CONFIG_DIR_DEFAULTS, mod.SHARED), [])

    def test_correct_relative_path(self) -> None:
        self.assertEqual(self.problems("{{ playbook_dir }}/../../config/vector"), [])

    def test_whitespace_in_the_expression_is_accepted(self) -> None:
        self.assertEqual(self.problems("{{playbook_dir}}/../../config/vector"), [])

    def test_hardcoded_path_message_names_the_cause(self) -> None:
        self.assertIn("does not use", self.problems("/etc/vector-shared")[0])

    def test_too_few_parents(self) -> None:
        self.assertTrue(self.problems("{{ playbook_dir }}/../config/vector"))

    def test_too_many_parents(self) -> None:
        self.assertTrue(self.problems("{{ playbook_dir }}/../../../config/vector"))

    def test_hardcoded_path_is_rejected(self) -> None:
        self.assertTrue(self.problems("/etc/vector-shared"))

    def test_missing_variable_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            defaults = Path(tmp) / "defaults.yml"
            defaults.write_text("other: 1\n")
            self.assertTrue(
                mod.default_path_problems(((defaults, "cfg_dir", Path(tmp)),), Path(tmp))
            )


class ResolvedConfigDirTests(unittest.TestCase):
    """resolved_config_dir fills `playbook_dir` into the role default."""

    def resolve(self, text: str, playbook_dir: Path) -> Path | None:
        with tempfile.TemporaryDirectory() as tmp:
            defaults = Path(tmp) / "defaults.yml"
            defaults.write_text(text)
            return mod.resolved_config_dir(defaults, "cfg_dir", playbook_dir)

    def test_plain_path(self) -> None:
        got = self.resolve('cfg_dir: "{{ playbook_dir }}/x"\n', Path("/a/b"))
        self.assertEqual(got, Path("/a/b/x"))

    def test_backslashes_in_the_playbook_dir_are_kept_literally(self) -> None:
        # As a re.sub template these would be read as group references or
        # escapes (`\1`, `\g<x>`, `\d`) and raise or change the path.
        for weird in (r"/a/\1/b", r"/a/\g<x>/b", r"/a/\d/b", "/a/\\\\/b"):
            with self.subTest(weird=weird):
                got = self.resolve('cfg_dir: "{{ playbook_dir }}/x"\n', Path(weird))
                self.assertEqual(got, Path(os.path.normpath(weird + "/x")))

    def test_variable_without_a_value_is_none(self) -> None:
        self.assertIsNone(self.resolve("cfg_dir:\n", Path("/a")))

    def test_missing_variable_is_none(self) -> None:
        self.assertIsNone(self.resolve("other: 1\n", Path("/a")))

    def test_empty_defaults_file_is_none(self) -> None:
        self.assertIsNone(self.resolve("", Path("/a")))

    def test_non_string_value_is_none(self) -> None:
        self.assertIsNone(self.resolve("cfg_dir: 7\n", Path("/a")))

    def test_value_without_the_placeholder_is_none(self) -> None:
        self.assertIsNone(self.resolve('cfg_dir: "/etc/vector"\n', Path("/a")))


class VectorPinTests(unittest.TestCase):
    """The hypervisor and the guests must pin the same Vector apt version."""

    def pins(self, a: str | None, b: str | None):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        paths = []
        for name, value in (("a.yml", a), ("b.yml", b)):
            path = Path(tmp.name) / name
            path.write_text("" if value is None else f'v: "{value}"\n')
            paths.append((path, "v"))
        return tuple(paths)

    def test_repo_pins_agree(self) -> None:
        self.assertEqual(mod.vector_pin_problems(), [])

    def test_equal_pins_pass(self) -> None:
        self.assertEqual(mod.vector_pin_problems(self.pins("0.61.0-1", "0.61.0-1")), [])

    def test_different_pins_fail_and_name_both(self) -> None:
        problems = mod.vector_pin_problems(self.pins("0.61.0-1", "0.62.0-1"))
        self.assertEqual(len(problems), 1)
        self.assertIn("0.61.0-1", problems[0])
        self.assertIn("0.62.0-1", problems[0])

    def test_missing_variable_fails(self) -> None:
        problems = mod.vector_pin_problems(self.pins("0.61.0-1", None))
        self.assertTrue(any("not a non-empty version string" in p for p in problems))

    def test_blank_pin_fails(self) -> None:
        problems = mod.vector_pin_problems(self.pins("  ", "0.61.0-1"))
        self.assertTrue(any("not a non-empty version string" in p for p in problems))

    def test_unreadable_file_fails(self) -> None:
        pins = ((Path("/nonexistent/vars.yml"), "v"),)
        self.assertTrue(any("cannot read" in p for p in mod.vector_pin_problems(pins)))

    def test_apt_tasks_use_the_pins(self) -> None:
        # A pin nobody installs from is decoration.
        for path, var in (
            (ROOT / "ansible/roles/vector/tasks/main.yml", "vector_version"),
            (
                ROOT / "collections/ansible_collections/fleet/debian_guest/roles/monitoring/tasks/main.yml",
                "debian_guest_vector_version",
            ),
        ):
            self.assertIn(f'"vector={{{{ {var} }}}}"', path.read_text(), str(path))


if __name__ == "__main__":
    raise SystemExit(unittest.main(verbosity=2))
