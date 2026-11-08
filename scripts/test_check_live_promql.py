#!/usr/bin/env python3
"""Tests for the pure parts of scripts/check-live-promql.py (no live Prometheus).

The live job is scheduled and needs the tailnet. These tests keep its logic
honest in merge CI: variable substitution, loaded-rule health and parity, the
HTTP error path, and that every real dashboard expr is resolvable so none is
silently skipped.
"""

from __future__ import annotations

import importlib.util
import json
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
OBS = ROOT / "collections/ansible_collections/fleet/debian_guest/roles/observability/files"


def load():
    spec = importlib.util.spec_from_file_location("check_live_promql", ROOT / "scripts/check-live-promql.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


M = load()


class DashboardQueryTests(unittest.TestCase):
    def q(self, expr):
        return M.dashboard_query(expr)

    def test_interval_variables(self):
        for var in ("$__rate_interval", "${__rate_interval}", "$__interval", "$__range", "$interval", "${interval}"):
            query, ok = self.q(f"rate(x[{var}])")
            self.assertEqual(query, "rate(x[5m])", var)
            self.assertTrue(ok, var)

    def test_interval_prefix_is_not_over_matched(self):
        # $interval_ms is a different variable and must stay unresolved.
        _, ok = self.q("rate(x[$interval_ms])")
        self.assertFalse(ok)

    def test_positive_label_variable_becomes_any_nonempty(self):
        for expr in ('x{host="$host"}', 'x{host=~"$host"}', 'x{host=~"${host:regex}"}', 'x{host=~"[[host]]"}'):
            query, ok = self.q(expr)
            self.assertEqual(query, 'x{host=~".+"}', expr)
            self.assertTrue(ok, expr)

    def test_negative_label_variable_is_not_mangled(self):
        for expr in ('x{host!="$host"}', 'x{host!~"$host"}'):
            query, ok = self.q(expr)
            self.assertEqual(query, 'x{host!="__none__"}', expr)
            self.assertTrue(ok, expr)
        self.assertNotIn("!=~", self.q('x{host!="$host"}')[0])

    def test_unresolved_variable_is_reported(self):
        for expr in ("topk($n, x)", "x offset $off", "x * $factor"):
            self.assertFalse(self.q(expr)[1], expr)

    def test_plain_expr_is_unchanged(self):
        query, ok = self.q('sum by (host) (rate(x{job="a"}[5m]))')
        self.assertEqual(query, 'sum by (host) (rate(x{job="a"}[5m]))')
        self.assertTrue(ok)

    def test_resolved_queries_have_no_dollar_left(self):
        query, _ = self.q('rate(x{host=~"$host",job!="$job"}[$__rate_interval])')
        self.assertNotIn("$", query)

    def test_every_real_dashboard_expr_resolves(self):
        exprs = []

        def walk(node):
            if isinstance(node, dict):
                if isinstance(node.get("expr"), str):
                    exprs.append(node["expr"])
                for value in node.values():
                    walk(value)
            elif isinstance(node, list):
                for value in node:
                    walk(value)

        for path in sorted((OBS / "dashboards").rglob("*.json")):
            walk(json.loads(path.read_text()))
        self.assertGreater(len(exprs), 300)  # not vacuous
        unresolved = [e for e in exprs if not M.dashboard_query(e)[1]]
        self.assertEqual(unresolved, [], "dashboard exprs the live check would skip")


def group(*rules):
    return {"name": "g", "rules": list(rules)}


def rule(name, health="ok", error=""):
    return {"name": name, "health": health, "lastError": error}


class RuleProblemTests(unittest.TestCase):
    def test_clean(self):
        self.assertEqual(M.rule_problems([group(rule("A"), rule("B"))], ["A", "B"]), [])

    def test_unhealthy_rule(self):
        problems = M.rule_problems([group(rule("A", health="err"))], ["A"])
        self.assertEqual(len(problems), 1)
        self.assertIn("A", problems[0])

    def test_unknown_health_is_a_problem(self):
        self.assertTrue(M.rule_problems([group(rule("A", health="unknown"))], ["A"]))

    def test_last_error_with_ok_health_is_a_problem(self):
        self.assertTrue(M.rule_problems([group(rule("A", error="many-to-many"))], ["A"]))

    def test_declared_but_not_loaded(self):
        problems = M.rule_problems([group(rule("A"))], ["A", "B"])
        self.assertEqual(problems, ["declared in rules.yaml but not loaded: B"])

    def test_loaded_but_not_declared_is_a_stale_file(self):
        problems = M.rule_problems([group(rule("A"), rule("Old"))], ["A"])
        self.assertEqual(len(problems), 1)
        self.assertIn("stale", problems[0])
        self.assertIn("Old", problems[0])

    def test_duplicate_names_across_groups_are_counted(self):
        live = [group(rule("A")), group(rule("A"))]
        self.assertEqual(M.rule_problems(live, ["A", "A"]), [])
        self.assertTrue(M.rule_problems([group(rule("A"))], ["A", "A"]))
        self.assertTrue(M.rule_problems(live, ["A"]))

    def test_empty_live_set_is_not_a_pass(self):
        self.assertTrue(M.rule_problems([], ["A"]))

    def test_declared_names_cover_alerts_and_records(self):
        doc = yaml.safe_load(
            "groups:\n- name: g\n  rules:\n  - alert: A\n    expr: up\n  - record: r:b\n    expr: up\n"
        )
        self.assertEqual(M.declared_rule_names(doc), ["A", "r:b"])

    def test_repo_rules_declare_many_names(self):
        doc = yaml.safe_load((OBS / "rules.yaml").read_text())
        self.assertGreater(len(M.declared_rule_names(doc)), 100)


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if "bad" in self.path:
            code, body = 400, {"status": "error", "error": "parse error"}
        elif "exec" in self.path:
            code, body = 422, {"status": "error", "error": "execution: many-to-many"}
        elif "weird" in self.path:
            code, body = 200, {"status": "error", "error": "odd"}
        else:
            code, body = 200, {"status": "success", "data": {"result": []}}
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


class QueryErrorTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = HTTPServer(("127.0.0.1", 0), Handler)
        cls.url = f"http://127.0.0.1:{cls.server.server_port}"
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()

    def test_success_is_none(self):
        self.assertIsNone(M.query_error(self.url, "up"))

    def test_parse_error_is_reported(self):
        self.assertEqual(M.query_error(self.url, "bad("), "parse error")

    def test_execution_error_is_reported(self):
        self.assertIn("many-to-many", M.query_error(self.url, "exec"))

    def test_error_status_with_200_is_reported(self):
        self.assertEqual(M.query_error(self.url, "weird"), "odd")


class WrapperTests(unittest.TestCase):
    def test_shell_wrapper_runs_the_python_audit(self):
        text = (ROOT / "scripts/check-live-promql.sh").read_text()
        self.assertIn('scripts/check-live-promql.py', text)

    def test_allowlist_entries_are_documented(self):
        text = (ROOT / "scripts/check-live-promql.sh").read_text()
        for name in ("apt_upgrades_pending", "immich", "ntfy"):
            self.assertIn(name, text.split("ALLOW_EMPTY_SELECTOR_REGEX=")[0], name)


if __name__ == "__main__":
    unittest.main()
