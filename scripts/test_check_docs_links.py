#!/usr/bin/env python3
"""Unit tests for check-docs-links.py (temp tree, no repo files)."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "check_docs_links", ROOT / "scripts" / "check-docs-links.py"
)
assert SPEC and SPEC.loader
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)


class MakeRefTests(unittest.TestCase):
    def test_inline_code(self) -> None:
        self.assertEqual(mod.make_refs("Run `make lint` first."), {"lint"})

    def test_inline_code_with_dollar(self) -> None:
        self.assertEqual(mod.make_refs("Run `$ make fmt-check`."), {"fmt-check"})

    def test_fenced_lines(self) -> None:
        text = "```bash\nmake deploy-host HOST=x\n  $ make ci\nls\n```\n"
        self.assertEqual(mod.make_refs(text), {"deploy-host", "ci"})

    def test_prose_is_ignored(self) -> None:
        self.assertEqual(mod.make_refs("We make it work and make worse."), set())

    def test_command_after_and_in_span(self) -> None:
        self.assertEqual(mod.make_refs("`cd x && make foo`"), {"foo"})

    def test_command_after_semicolon_and_pipe_in_span(self) -> None:
        self.assertEqual(mod.make_refs("`a; make b` and `c | make d`"), {"b", "d"})

    def test_make_inside_a_word_is_ignored(self) -> None:
        self.assertEqual(mod.make_refs("`cmake build` and `remake x`"), set())

    def test_glob_is_ignored(self) -> None:
        self.assertEqual(mod.make_refs("a dedicated `make check-*` target"), set())

    def test_make_outside_fence_line_start_is_ignored(self) -> None:
        self.assertEqual(mod.make_refs("make lint\n"), set())


class LinkTargetTests(unittest.TestCase):
    """Every link form in the module docstring, pinned."""

    def targets(self, text: str) -> list[str]:
        return mod.link_targets(text)

    # checked
    def test_inline_link(self) -> None:
        self.assertEqual(self.targets("See [b](b.md) now."), ["b.md"])

    def test_image(self) -> None:
        self.assertEqual(self.targets("![diagram](img/a.png)"), ["img/a.png"])

    def test_titled_link_double_and_single_quotes(self) -> None:
        self.assertEqual(self.targets('[x](a.md "A title")'), ["a.md"])
        self.assertEqual(self.targets("[x](a.md 'A title')"), ["a.md"])

    def test_angle_bracket_destination_with_spaces(self) -> None:
        self.assertEqual(self.targets("[x](<my notes.md>)"), ["my notes.md"])

    def test_angle_bracket_destination_with_title(self) -> None:
        self.assertEqual(self.targets('[x](<my notes.md> "t")'), ["my notes.md"])

    def test_percent_encoded_path_is_decoded(self) -> None:
        self.assertEqual(self.targets("[x](my%20file.md)"), ["my file.md"])

    def test_one_level_of_balanced_parentheses(self) -> None:
        self.assertEqual(self.targets("[x](file(1).md)"), ["file(1).md"])

    def test_reference_definition(self) -> None:
        self.assertEqual(self.targets("[b][ref]\n\n[ref]: ../b.md\n"), ["../b.md"])

    def test_reference_definition_with_title_and_angle_brackets(self) -> None:
        self.assertEqual(self.targets('[r1]: <a b.md> "T"\n[r2]: c.md \'T\'\n'), ["a b.md", "c.md"])

    def test_indented_reference_definition_up_to_three_spaces(self) -> None:
        self.assertEqual(self.targets("   [r]: c.md"), ["c.md"])
        self.assertEqual(self.targets("    [r]: c.md"), [])  # four spaces is code

    def test_links_inside_code_are_still_checked(self) -> None:
        self.assertEqual(self.targets("`[x](a.md)`\n```\n[y](b.md)\n```\n"), ["a.md", "b.md"])

    # stripped
    def test_fragment_is_stripped_and_not_validated(self) -> None:
        self.assertEqual(self.targets("[x](a.md#no-such-heading)"), ["a.md"])

    def test_query_is_stripped(self) -> None:
        self.assertEqual(self.targets("[x](a.md?raw=1#h)"), ["a.md"])

    def test_fragment_only_link_is_skipped(self) -> None:
        self.assertEqual(self.targets("[x](#section)"), [])

    def test_encoded_fragment_separator_is_not_a_fragment(self) -> None:
        self.assertEqual(self.targets("[x](a%23b.md)"), ["a#b.md"])

    # ignored
    def test_external_schemes_are_ignored(self) -> None:
        for url in ("https://x.example/a", "http://x", "mailto:a@b", "ftp://h/f", "tel:+1"):
            with self.subTest(url=url):
                self.assertEqual(self.targets(f"[x]({url})"), [])
                self.assertEqual(self.targets(f"[r]: {url}"), [])

    def test_autolink_and_raw_html_are_ignored(self) -> None:
        self.assertEqual(self.targets("<https://x.example> and <a href=\"gone.md\">x</a>"), [])

    def test_footnote_definition_is_not_a_link(self) -> None:
        self.assertEqual(self.targets("[^1]: see the note"), [])

    def test_reference_use_without_a_definition_is_ignored(self) -> None:
        self.assertEqual(self.targets("[text][nowhere] and [collapsed][]"), [])

    def test_prose_in_brackets_is_not_a_link(self) -> None:
        self.assertEqual(self.targets("a [b] c (d.md) e"), [])


class MakeTargetTests(unittest.TestCase):
    def test_targets_exclude_variable_assignments(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        (Path(tmp.name) / "Makefile").write_text(
            "HOSTS := a b\n.PHONY: lint ci\nlint:\n\techo\nci: lint\n\techo\n"
        )
        with mock.patch.object(mod, "ROOT", Path(tmp.name)):
            self.assertEqual(mod.make_targets(), {"lint", "ci"})


class MainTests(unittest.TestCase):
    def run_tree(self, files: dict[str, str]) -> tuple[int, str]:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name).resolve()
        for rel, text in files.items():
            path = root / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        err = io.StringIO()
        with (
            mock.patch.object(mod, "ROOT", root),
            contextlib.redirect_stderr(err),
            contextlib.redirect_stdout(io.StringIO()),
        ):
            rc = mod.main()
        return rc, err.getvalue()

    def test_ok(self) -> None:
        rc, err = self.run_tree(
            {
                "Makefile": "lint:\n\techo\n",
                "scripts/a.sh": "",
                "docs/a.md": "See [b](b.md), `make lint`, scripts/a.sh.\n",
                "docs/b.md": "# b\n",
            }
        )
        self.assertEqual((rc, err), (0, ""))

    def test_broken_link(self) -> None:
        rc, err = self.run_tree({"Makefile": "", "docs/a.md": "[x](gone.md)\n"})
        self.assertEqual(rc, 1)
        self.assertIn("docs/a.md: missing gone.md", err)

    def test_each_link_form_reports_a_missing_file(self) -> None:
        forms = {
            "inline": "[x](gone.md)\n",
            "titled": '[x](gone.md "title")\n',
            "angle": "[x](<gone file.md>)\n",
            "encoded": "[x](gone%20file.md)\n",
            "reference": "[x][r]\n\n[r]: gone.md\n",
            "fragment": "[x](gone.md#h)\n",
        }
        for name, text in forms.items():
            with self.subTest(form=name):
                rc, err = self.run_tree({"Makefile": "", "docs/a.md": text})
                self.assertEqual(rc, 1, err)
                self.assertIn("docs/a.md: missing gone", err)

    def test_each_link_form_accepts_an_existing_file(self) -> None:
        files = {"Makefile": "", "docs/b.md": "# b\n", "docs/my file.md": "# f\n"}
        forms = {
            "titled": '[x](b.md "title")\n',
            "angle": "[x](<my file.md>)\n",
            "encoded": "[x](my%20file.md)\n",
            "reference": "[x][r]\n\n[r]: b.md\n",
            "fragment": "[x](b.md#anything-at-all)\n",
            "fragment only": "[x](#top)\n",
        }
        for name, text in forms.items():
            with self.subTest(form=name):
                rc, err = self.run_tree({**files, "docs/a.md": text})
                self.assertEqual((rc, err), (0, ""))

    def test_missing_script(self) -> None:
        rc, err = self.run_tree({"Makefile": "", "docs/a.md": "`scripts/gone.sh`\n"})
        self.assertEqual(rc, 1)
        self.assertIn("missing scripts/gone.sh", err)

    def test_missing_make_target(self) -> None:
        rc, err = self.run_tree(
            {"Makefile": "lint:\n\techo\n", "docs/a.md": "Run `make deploy-proxmox`.\n"}
        )
        self.assertEqual(rc, 1)
        self.assertIn("no Makefile target `deploy-proxmox`", err)

    def test_adr_is_historical_and_skipped(self) -> None:
        rc, err = self.run_tree(
            {
                "Makefile": "",
                "docs/adr/old.md": "[x](gone.md) `make removed` `scripts/gone.sh`\n",
            }
        )
        self.assertEqual((rc, err), (0, ""))


if __name__ == "__main__":
    raise SystemExit(unittest.main(verbosity=2))
