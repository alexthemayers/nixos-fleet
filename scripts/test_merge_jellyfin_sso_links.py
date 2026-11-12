#!/usr/bin/env python3
"""CanonicalLinks merge keeps the repo SSO config and adds server users."""

from __future__ import annotations

import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ROLE = ROOT / "collections/ansible_collections/fleet/debian_guest/roles/apps"
SPEC = importlib.util.spec_from_file_location(
    "merge_jellyfin_sso_links", ROOT / "scripts" / "merge_jellyfin_sso_links.py"
)
assert SPEC and SPEC.loader
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)

REPO = """<?xml version="1.0" encoding="utf-8"?>
<PluginConfiguration>
  <OidConfigs>
    <item>
      <value>
        <PluginConfiguration>
          <OidSecret>@OID_SECRET@</OidSecret>
          <EnableAuthorization>true</EnableAuthorization>
          <CanonicalLinks>
            <item>
              <key>
                <string>alex.mayers</string>
              </key>
              <value>
                <guid>fc58d58d-7e59-4060-a220-791bf624deef</guid>
              </value>
            </item>
          </CanonicalLinks>
        </PluginConfiguration>
      </value>
    </item>
  </OidConfigs>
</PluginConfiguration>
"""


def live(secret: str, *links: tuple[str, str]) -> str:
    items = []
    for user, guid in links:
        items.append(
            "<item><key><string>"
            + user
            + "</string></key><value><guid>"
            + guid
            + "</guid></value></item>"
        )
    return (
        "<PluginConfiguration><OidSecret>"
        + secret
        + "</OidSecret><CanonicalLinks>"
        + "".join(items)
        + "</CanonicalLinks></PluginConfiguration>"
    )


class MergeTests(unittest.TestCase):
    def test_adds_only_new_users_and_keeps_the_placeholder(self) -> None:
        updated = mod.merge(
            REPO,
            live(
                "real-client-secret",
                ("alex.mayers", "fc58d58d-7e59-4060-a220-791bf624deef"),
                ("nica", "B9FEE142-B675-462D-B676-E962A69EAF4D"),
            ),
        )
        assert updated is not None
        self.assertIn("<OidSecret>@OID_SECRET@</OidSecret>", updated)
        self.assertNotIn("real-client-secret", updated)
        self.assertIn("<string>nica</string>", updated)
        self.assertIn("<guid>b9fee142-b675-462d-b676-e962a69eaf4d</guid>", updated)
        self.assertLess(
            updated.index("<string>alex.mayers</string>"),
            updated.index("<string>nica</string>"),
        )
        self.assertIn("<EnableAuthorization>true</EnableAuthorization>", updated)

    def test_existing_user_keeps_the_repo_guid(self) -> None:
        updated = mod.merge(
            REPO,
            live("secret", ("alex.mayers", "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")),
        )
        self.assertIsNone(updated)

    def test_invalid_username_is_not_inserted(self) -> None:
        updated = mod.merge(
            REPO,
            live("secret", ("bad user", "b9fee142-b675-462d-b676-e962a69eaf4d")),
        )
        self.assertIsNone(updated)

    def test_missing_placeholder_is_refused(self) -> None:
        with self.assertRaises(ValueError):
            mod.merge(REPO.replace("@OID_SECRET@", "already-a-secret"), live("x", ("nica", "b9fee142-b675-462d-b676-e962a69eaf4d")))

    def test_main_writes_the_repo_file_and_reports_updated(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / "SSO-Auth.xml"
            live_path = Path(tmp) / "live.xml"
            repo.write_text(REPO)
            live_path.write_text(live("secret", ("nica", "b9fee142-b675-462d-b676-e962a69eaf4d")))
            self.assertEqual(mod.main(["merge", str(repo), str(live_path)]), mod.UPDATED)
            self.assertEqual(mod.main(["merge", str(repo), str(live_path)]), mod.UNCHANGED)
            self.assertIn("@OID_SECRET@", repo.read_text())

    def test_real_repo_file_accepts_one_new_user(self) -> None:
        repo = (ROLE / "files" / "jellyfin" / "plugins" / "SSO-Auth.xml").read_text()
        extra = live(
            "real-client-secret",
            ("new.user", "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"),
        )
        updated = mod.merge(repo, extra)
        assert updated is not None
        self.assertIn("@OID_SECRET@", updated)
        self.assertNotIn("real-client-secret", updated)
        self.assertIn("<string>new.user</string>", updated)
        self.assertIn("<string>nica</string>", updated)
        self.assertIsNone(mod.merge(updated, extra))

    def test_role_task_points_at_this_script(self) -> None:
        task = (ROLE / "tasks" / "jellyfin.yml").read_text()
        script = (ROLE / "../../../../../../scripts/merge_jellyfin_sso_links.py").resolve()
        self.assertEqual(script, ROOT / "scripts" / "merge_jellyfin_sso_links.py")
        self.assertIn(
            "{{ role_path }}/../../../../../../scripts/merge_jellyfin_sso_links.py",
            task,
        )
        defaults = (ROLE / "defaults" / "main.yml").read_text()
        self.assertIn(
            "/run/jellyfin/live/config/plugins/configurations/SSO-Auth.xml:/config/plugins/configurations/SSO-Auth.xml:rw",
            defaults,
        )
        render = (ROLE / "files" / "jellyfin-render-config.sh").read_text()
        self.assertIn('chmod 0640 "${live}/config/plugins/configurations/SSO-Auth.xml"', render)


if __name__ == "__main__":
    raise SystemExit(unittest.main(verbosity=2))
