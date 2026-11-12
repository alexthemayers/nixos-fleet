#!/usr/bin/env python3
"""Add Jellyfin SSO users that exist only on the server.

The live SSO-Auth.xml holds the OIDC client secret. This copies new
CanonicalLinks entries into the repo file and leaves every other element,
including ``@OID_SECRET@``, as it is in the repo.
"""

from __future__ import annotations

import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

UNCHANGED = 0
UPDATED = 10

USER_RE = re.compile(r"^[A-Za-z0-9._+-]{1,64}$")
GUID_RE = re.compile(
    r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"
)
SECRET_PLACEHOLDER = "@OID_SECRET@"


def _local(tag: str) -> str:
    return tag.rsplit("}", 1)[-1]


def canonical_links(text: str) -> list[tuple[str, str]]:
    """(username, guid) pairs in document order. Later duplicates lose."""
    root = ET.fromstring(text)
    found: list[tuple[str, str]] = []
    for node in root.iter():
        if _local(node.tag) != "CanonicalLinks":
            continue
        for item in list(node):
            if _local(item.tag) != "item":
                continue
            username = guid = None
            for el in item.iter():
                if username is None and _local(el.tag) == "string":
                    username = (el.text or "").strip()
                elif guid is None and _local(el.tag) == "guid":
                    guid = (el.text or "").strip()
            if username and guid:
                found.append((username, guid))
    return found


def oid_secret(text: str) -> str | None:
    root = ET.fromstring(text)
    for el in root.iter():
        if _local(el.tag) == "OidSecret":
            return (el.text or "").strip()
    return None


def _item_xml(username: str, guid: str, indent: str) -> str:
    inner = indent + "  "
    key = inner + "  "
    return (
        f"{indent}<item>\n"
        f"{inner}<key>\n"
        f"{key}<string>{username}</string>\n"
        f"{inner}</key>\n"
        f"{inner}<value>\n"
        f"{key}<guid>{guid}</guid>\n"
        f"{inner}</value>\n"
        f"{indent}</item>\n"
    )


def merge(repo_text: str, live_text: str) -> str | None:
    """Return the updated repo text, or None when no new user is added."""
    if SECRET_PLACEHOLDER not in repo_text:
        raise ValueError("repo SSO config has no @OID_SECRET@ placeholder")
    repo_links = canonical_links(repo_text)
    known = {user for user, _guid in repo_links}
    additions: list[tuple[str, str]] = []
    for username, guid in canonical_links(live_text):
        if not USER_RE.fullmatch(username) or not GUID_RE.fullmatch(guid):
            print(f"skipping invalid SSO link {username!r}", file=sys.stderr)
            continue
        if username in known:
            continue
        additions.append((username, guid.lower()))
        known.add(username)
    if not additions:
        return None
    additions.sort(key=lambda pair: pair[0])

    match = re.search(
        r"^(?P<indent>[ \t]*)<CanonicalLinks>\n(?P<body>.*)^(?P=indent)</CanonicalLinks>",
        repo_text,
        re.M | re.S,
    )
    if match is None:
        raise ValueError("repo SSO config has no CanonicalLinks element")
    item = re.search(r"^(?P<item>[ \t]*)<item>", match.group("body"), re.M)
    item_indent = item.group("item") if item else match.group("indent") + "  "
    block = "".join(_item_xml(user, guid, item_indent) for user, guid in additions)
    updated = (
        repo_text[: match.end("body")] + block + repo_text[match.end("body") :]
    )
    if oid_secret(updated) != SECRET_PLACEHOLDER:
        raise ValueError("refusing to write an OIDC client secret into the repo")
    live_secret = oid_secret(live_text)
    if live_secret and live_secret != SECRET_PLACEHOLDER and live_secret in updated:
        raise ValueError("refusing to write an OIDC client secret into the repo")
    return updated


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(
            "usage: merge_jellyfin_sso_links.py REPO_XML LIVE_XML",
            file=sys.stderr,
        )
        return 2
    repo = Path(argv[1])
    live_arg = argv[2]
    live_text = sys.stdin.read() if live_arg == "-" else Path(live_arg).read_text()
    try:
        updated = merge(repo.read_text(), live_text)
    except (ET.ParseError, ValueError) as exc:
        print(str(exc), file=sys.stderr)
        return 2
    if updated is None:
        return UNCHANGED
    repo.write_text(updated)
    return UPDATED


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
