#!/usr/bin/env python3
"""Guard the image pre-pull in roles/apps/tasks/container.yml.

The unit template sets TMPDIR to /run/user/<uid>, a tmpfs that counts against
MemoryHigh. `podman run` pulls a missing image inside that cgroup, and layer
unpacking fills the cap: Vaultwarden 1.37.5 sat for 7 minutes with 41k
memory.high events on 2026-11-08, then pulled in 7 s outside the unit. The role
pulls the pinned image first, as the app user, with TMPDIR on disk. CI cannot
start a unit, so this pins the shape of that task and runs its `when` over the
real app list. docs/runbooks/updates.md
"""

import sys
import unittest
from pathlib import Path

try:
    import jinja2
    import yaml
except ImportError:
    sys.exit("test_apps_image_pull.py needs PyYAML and jinja2")

ROOT = Path(__file__).resolve().parents[1]
ROLE = ROOT / "collections/ansible_collections/fleet/debian_guest/roles/apps"
CONTAINER = ROLE / "tasks/container.yml"
DEFAULTS = ROLE / "defaults/main.yml"
TEMPLATE = ROLE / "templates/container.service.j2"

CHECK = "Check the pinned image is in the app user's storage"
PULL = "Pull the pinned image outside the unit's memory cap"
ENABLE = "Enable the Podman unit"
INSTALL = "Install the rootless Podman unit"


def by_name(tasks, name):
    (task,) = [t for t in tasks if t.get("name") == name]
    return task


def render(expr, **ctx):
    env = jinja2.Environment()
    return env.from_string("{{ " + expr + " }}").render(**ctx)


class PullTaskTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.tasks = yaml.safe_load(CONTAINER.read_text(encoding="utf-8"))
        cls.defaults = yaml.safe_load(DEFAULTS.read_text(encoding="utf-8"))
        cls.apps = cls.defaults["debian_guest_podman_apps"]
        cls.users = {u["name"]: u for u in cls.defaults["debian_guest_app_users"]}

    def names(self):
        return [t.get("name") for t in self.tasks]

    def test_the_unit_still_puts_tmpdir_on_the_tmpfs(self) -> None:
        # If the template moves TMPDIR off /run/user the pull no longer fights
        # the cap and this guard goes away with that change.
        self.assertIn("TMPDIR=/run/user/", TEMPLATE.read_text(encoding="utf-8"))

    def test_the_unit_still_has_a_memory_high_cap(self) -> None:
        self.assertIn("MemoryHigh=", TEMPLATE.read_text(encoding="utf-8"))

    def test_exec_start_post_is_on_its_own_line(self) -> None:
        # Ansible trim_blocks eats the newline after ExecStart's trailing
        # {% endfor %}; without a blank line, ExecStartPost glues onto the
        # image digest and podman rejects the reference (Tdarr 2026-11-14).
        tdarr = next(a for a in self.apps if a["name"] == "tdarr")
        self.assertTrue(tdarr.get("exec_start_post"), "tdarr must keep exec_start_post")
        env = jinja2.Environment(trim_blocks=True, lstrip_blocks=False)
        env.filters["dict2items"] = lambda d: [{"key": k, "value": v} for k, v in d.items()]
        env.filters["quote"] = lambda s: "'" + str(s).replace("'", "'\"'\"'") + "'"
        out = env.from_string(TEMPLATE.read_text(encoding="utf-8")).render(
            item=tdarr,
            debian_guest_app_users=list(self.users.values()),
        )
        digest = tdarr["image"].rsplit("@", 1)[-1]
        self.assertIn(digest, out)
        self.assertNotIn(digest + "ExecStartPost=", out)
        post_lines = [ln for ln in out.splitlines() if ln.startswith("ExecStartPost=")]
        self.assertEqual(post_lines, [f"ExecStartPost={c}" for c in tdarr["exec_start_post"]])
        self.assertIn("TimeoutStartSec=180", out)
        self.assertIn("TimeoutStopSec=60", out)
        stop_lines = [ln for ln in out.splitlines() if ln.startswith("ExecStop=")]
        self.assertEqual(stop_lines, [f"ExecStop={c}" for c in tdarr["exec_stop"]])

    def test_the_pull_is_installed_before_the_unit_is_started(self) -> None:
        n = self.names()
        self.assertLess(n.index(CHECK), n.index(PULL))
        self.assertLess(n.index(PULL), n.index(INSTALL))
        self.assertLess(n.index(PULL), n.index(ENABLE))

    def argv(self, name):
        return by_name(self.tasks, name)["ansible.builtin.command"]["argv"]

    def test_both_commands_run_as_the_app_user_with_tmpdir_on_disk(self) -> None:
        for name in (CHECK, PULL):
            with self.subTest(task=name):
                argv = self.argv(name)
                self.assertEqual(argv[:4], ["runuser", "-u", "{{ item.user }}", "--"])
                self.assertIn("TMPDIR=/var/tmp", argv)
                self.assertFalse([a for a in argv if "TMPDIR=/run" in a])
                self.assertTrue(any(a.startswith("XDG_RUNTIME_DIR=/run/user/") for a in argv))
                self.assertEqual(
                    by_name(self.tasks, name)["ansible.builtin.command"]["chdir"], "/"
                )

    def test_check_distinguishes_missing_from_broken(self) -> None:
        check = by_name(self.tasks, CHECK)
        self.assertEqual(self.argv(CHECK)[-3:], ["image", "exists", "{{ item.image }}"])
        self.assertFalse(check["changed_when"])
        # podman image exists: 0 present, 1 missing, anything else is an error.
        self.assertIn("not in [0, 1]", check["failed_when"])
        self.assertIn(".rc", check["failed_when"])

    def test_pull_runs_only_when_the_check_says_missing(self) -> None:
        pull = by_name(self.tasks, PULL)
        self.assertEqual(self.argv(PULL)[-2:], ["--quiet", "{{ item.image }}"])
        self.assertIn("pull", self.argv(PULL))
        conds = " ".join(pull["when"])
        self.assertRegex(conds, r"debian_guest_apps_image_present\.rc.*==\s*1")
        self.assertTrue(pull["changed_when"])

    def test_the_three_tasks_skip_local_builds(self) -> None:
        names = (
            "Create the runtime directory podman needs for a pull",
            CHECK,
            PULL,
        )
        for name in names:
            with self.subTest(task=name):
                when = by_name(self.tasks, name)["when"]
                when = " ".join(when) if isinstance(when, list) else when
                self.assertIn("localhost/", when)

    def test_every_app_user_has_a_uid_for_the_runtime_dir(self) -> None:
        for app in self.apps:
            with self.subTest(app=app["name"]):
                self.assertIn(app["user"], self.users)
                self.assertIsInstance(self.users[app["user"]]["uid"], int)

    def pulled(self):
        when = by_name(self.tasks, "Create the runtime directory podman needs for a pull")[
            "when"
        ]
        return {
            a["name"]
            for a in self.apps
            if render(when, item=a).strip() == "True"
        }

    def test_the_when_run_over_the_real_apps_pulls_registry_images(self) -> None:
        pulled = self.pulled()
        # Non-vacuous: the apps whose bumps motivated this must be in it.
        for name in ("vaultwarden", "keycloak", "vikunja", "immich-server"):
            self.assertIn(name, pulled)

    def test_the_when_run_over_the_real_apps_skips_local_builds(self) -> None:
        local = {a["name"] for a in self.apps if a["image"].startswith("localhost/")}
        self.assertTrue(local, "no local builds left; delete this test")
        self.assertFalse(local & self.pulled())


if __name__ == "__main__":
    raise SystemExit(unittest.main(verbosity=2))
