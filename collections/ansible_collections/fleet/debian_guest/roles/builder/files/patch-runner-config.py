#!/usr/bin/env python3
"""Set the CI container caps and the allowed image pull policies.

Writes only when a key is missing. Does not set `pull_policy`: jobs that
do not ask still use the runner default (`always`). Prints "changed" to
stdout when the file was updated so Ansible can report changed_when
accurately.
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

start = text.find("[runners.docker]")
if start < 0:
    sys.stderr.write("config.toml has no [runners.docker] section\n")
    sys.exit(1)
rest = text[start + len("[runners.docker]") :]
end = rest.find("\n[")
section = rest[:end] if end >= 0 else rest
tail = rest[end:] if end >= 0 else ""
lines = section.splitlines()
keys_present = set()
for line in lines:
    stripped = line.strip()
    if not stripped or stripped.startswith("#") or "=" not in stripped:
        continue
    keys_present.add(stripped.split("=", 1)[0].strip())
missing = [key for key in wanted if key not in keys_present]
if not missing:
    sys.exit(0)
for key in missing:
    lines.append(f"    {key} = {wanted[key]}")
new_section = "\n".join(lines)
path.write_text(text[:start] + "[runners.docker]" + new_section + tail)
print("changed")
