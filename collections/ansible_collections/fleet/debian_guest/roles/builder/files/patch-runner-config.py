#!/usr/bin/env python3
"""Set the CI container caps and the allowed image pull policies.

Writes only when a key is missing, in every `[runners.docker]` table.
Does not set `pull_policy`: jobs that do not ask still use the runner
default (`always`). Prints "changed" to stdout when the file was updated
so Ansible can report changed_when accurately.
"""

import sys
from pathlib import Path

path = Path(sys.argv[1])
text = path.read_text()
wanted = {
    "memory": '"12g"',
    "memory_swap": '"12g"',
    "cpus": '"3"',
    "privileged": "false",
    "host": '"unix:///run/gitlab-runner/podman.sock"',
    # Permit if-not-present. Do not set pull_policy; unset stays always.
    "allowed_pull_policies": '["always", "if-not-present"]',
}

def section_end(lines, header):
    # gitlab-runner indents subtables, so the next header is not at column 0.
    return next(
        (
            i
            for i, line in enumerate(lines[header + 1 :], start=header + 1)
            if line.strip().startswith("[")
        ),
        len(lines),
    )


def keys_in(lines, header, end):
    keys = set()
    for line in lines[header + 1 : end]:
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or "=" not in stripped:
            continue
        keys.add(stripped.split("=", 1)[0].strip())
    return keys


# gitlab-runner indents subtables, so a following header is not at column 0.
lines = text.splitlines(keepends=True)
headers = [i for i, line in enumerate(lines) if line.strip() == "[runners.docker]"]
if not headers:
    sys.stderr.write("config.toml has no [runners.docker] section\n")
    sys.exit(1)
changed = False
# Later tables first, so an insert does not shift an earlier header.
for header in reversed(headers):
    end = section_end(lines, header)
    missing = [key for key in wanted if key not in keys_in(lines, header, end)]
    if not missing:
        continue
    if end > 0 and not lines[end - 1].endswith("\n"):
        lines[end - 1] += "\n"
    lines[end:end] = [f"    {key} = {wanted[key]}\n" for key in missing]
    changed = True
if not changed:
    sys.exit(0)
updated = "".join(lines)
if not updated.endswith("\n"):
    updated += "\n"
path.write_text(updated)
print("changed")
