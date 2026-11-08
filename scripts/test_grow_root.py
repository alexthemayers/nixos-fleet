#!/usr/bin/env python3
"""Tests for roles/base/files/grow-root.sh.

The script grows the root partition and filesystem on a Debian guest. It
assumes an ext4 root that is the last partition. These tests run it against
shimmed findmnt/lsblk/growpart/resize2fs/blockdev so each layout and failure
path is exercised without touching a disk. What must hold:

- a layout it does not support is refused with exit 1 BEFORE growpart runs
- growpart "no change" (exit 1) is success and quiet
- any other growpart failure stops the script and skips resize2fs
"""

import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# Not "bash" by name through a fixed PATH: the CI image keeps bash in the Nix
# store, not in /usr/bin or /bin.
BASH = shutil.which("bash")
SCRIPT = (
    ROOT
    / "collections/ansible_collections/fleet/debian_guest/roles/base/files/grow-root.sh"
)

SHIMS = {
    "findmnt": r"""#!/bin/sh
case "$*" in
  *FSTYPE*) echo "${FS_TYPE}" ;;
  *SOURCE*) echo /dev/vda1 ;;
  *SIZE*)   echo 1 ;;  # usable bytes: always below the partition, must be ignored
esac
""",
    "readlink": '#!/bin/sh\nshift; echo "$1"\n',
    "lsblk": r"""#!/bin/sh
case "$*" in
  *PKNAME*) echo vda ;;
  *"-o NAME /dev"*) echo vda1 ;;
  *NAME,START*) printf '%b' "${LSBLK_LIST}" ;;
esac
""",
    "growpart": '#!/bin/sh\necho growpart >>"$CALLS"\necho "${GROWPART_MSG:-}"\nexit "${GROWPART_RC:-1}"\n',
    "resize2fs": '#!/bin/sh\necho resize2fs >>"$CALLS"\n',
    "blockdev": '#!/bin/sh\necho "${PART_BYTES}"\n',
    # `tune2fs -l`: what the script trusts for the ext4 size. TUNE2FS_OUT, when
    # set, replaces the output so a missing field can be exercised.
    "tune2fs": r"""#!/bin/sh
if [ -n "${TUNE2FS_OUT+x}" ]; then printf '%b' "$TUNE2FS_OUT"; exit 0; fi
echo "Block count:              ${FS_BLOCKS}"
echo "Reserved block count:     1"
echo "Block size:               ${BLOCK_SIZE}"
""",
    "sleep": "#!/bin/sh\nexit 0\n",
}

# `lsblk -lnb -o NAME,START -x START /dev/vda`: the disk row has no START.
# The guest's root is vda1.
ROOT_IS_NOT_LAST = "vda\\nvda1 2048\\nvda2 3000000\\n"


class GrowRootTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name)
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        for name, body in SHIMS.items():
            path = self.bin / name
            path.write_text(body)
            path.chmod(path.stat().st_mode | stat.S_IXUSR)
        self.sysfs = self.dir / "sys"
        (self.sysfs / "class/block/vda1").mkdir(parents=True)
        (self.sysfs / "class/block/vda1/partition").write_text("1\n")
        self.calls = self.dir / "calls"
        self.calls.write_text("")

    def run_script(self, **env):
        block_size = int(env.pop("BLOCK_SIZE", 1))
        fs_bytes = int(env.pop("FS_BYTES", 1000))
        full = {
            "BLOCK_SIZE": str(block_size),
            "FS_BLOCKS": str(fs_bytes // block_size),
            # Shims first; every other tool (awk, ...) comes from the real PATH.
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "GROW_ROOT_SYSFS": str(self.sysfs),
            "CALLS": str(self.calls),
            "FS_TYPE": "ext4",
            "PART_BYTES": "1000",
            "LSBLK_LIST": self.LAST,
            "GROWPART_RC": "1",
            **{k: str(v) for k, v in env.items()},
        }
        return subprocess.run(
            [BASH, str(SCRIPT)], env=full, capture_output=True, text=True, check=False
        )

    def called(self):
        return self.calls.read_text().split()

    # vda1 (root) starts last on the disk: the supported layout.
    LAST = "vda\\nvda2 2048\\nvda1 3000000\\n"

    def test_nothing_to_do_is_quiet_success(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "")
        self.assertEqual(self.called(), ["growpart"])

    def test_partition_grown_reports_changed(self):
        result = self.run_script(GROWPART_RC="0", FS_BYTES="1000", PART_BYTES="1000")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "changed")

    def test_filesystem_smaller_than_partition_is_resized(self):
        result = self.run_script(FS_BYTES="1000", PART_BYTES="2000")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "changed")
        self.assertEqual(self.called(), ["growpart", "resize2fs"])

    def test_filesystem_equal_to_partition_is_not_resized(self):
        self.run_script(FS_BYTES="2000", PART_BYTES="2000")
        self.assertNotIn("resize2fs", self.called())

    def test_real_converged_guest_reports_nothing(self):
        # proxmox-observability-debian on 2026-11-08: 52396027 4k blocks against
        # a partition 3584 bytes longer (under one block). findmnt said 211 GB.
        result = self.run_script(
            BLOCK_SIZE=4096, FS_BYTES=52396027 * 4096, PART_BYTES=214614130176
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "")
        self.assertNotIn("resize2fs", self.called())

    def test_a_whole_block_shortfall_is_resized(self):
        result = self.run_script(
            BLOCK_SIZE=4096, FS_BYTES=52396027 * 4096, PART_BYTES=52396027 * 4096 + 4096
        )
        self.assertEqual(result.stdout.strip(), "changed")
        self.assertIn("resize2fs", self.called())

    def test_findmnt_usable_size_is_not_the_measure(self):
        # The shim's findmnt SIZE is 1; equal ext4 geometry must still be quiet.
        result = self.run_script(FS_BYTES=5000, PART_BYTES=5000)
        self.assertEqual(result.stdout.strip(), "")
        self.assertNotIn("resize2fs", self.called())

    def test_unreadable_geometry_is_refused_not_guessed(self):
        for out in ("", "Block size: 4096\n", "Block count: 100\n", "Block count: x\nBlock size: 4096\n",
                    "Block count: 100\nBlock size: 0\n"):
            self.calls.write_text("")
            result = self.run_script(TUNE2FS_OUT=out, PART_BYTES=10**9)
            self.assertEqual(result.returncode, 1, repr(out))
            self.assertIn("could not read the ext4 block count", result.stderr)
            self.assertNotIn("resize2fs", self.called(), repr(out))

    def test_non_ext4_root_is_refused_before_any_change(self):
        for fstype in ("xfs", "btrfs", "zfs"):
            self.calls.write_text("")
            result = self.run_script(FS_TYPE=fstype, GROWPART_RC="0")
            self.assertEqual(result.returncode, 1, fstype)
            self.assertIn(fstype, result.stderr)
            self.assertIn("not ext4", result.stderr)
            self.assertEqual(self.called(), [], f"{fstype}: nothing may run")
            self.assertEqual(result.stdout, "")

    def test_root_not_last_partition_is_refused_before_any_change(self):
        result = self.run_script(LSBLK_LIST=ROOT_IS_NOT_LAST, GROWPART_RC="0")
        self.assertEqual(result.returncode, 1)
        self.assertIn("not the last partition", result.stderr)
        self.assertEqual(self.called(), [])

    def test_unresolvable_partition_is_refused(self):
        (self.sysfs / "class/block/vda1/partition").unlink()
        result = self.run_script(GROWPART_RC="0")
        self.assertEqual(result.returncode, 1)
        self.assertIn("could not resolve", result.stderr)
        self.assertEqual(self.called(), [])

    def test_growpart_failure_stops_before_resize2fs(self):
        result = self.run_script(
            GROWPART_RC="2", GROWPART_MSG="boom", FS_BYTES="1", PART_BYTES="2"
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("growpart failed (2)", result.stderr)
        self.assertEqual(self.called(), ["growpart"])


class WiringTests(unittest.TestCase):
    def test_base_role_runs_the_script_and_reads_its_output(self):
        tasks = (SCRIPT.parent.parent / "tasks/main.yml").read_text()
        self.assertIn("src: grow-root.sh", tasks)
        self.assertIn("/usr/local/sbin/fleet-grow-root", tasks)
        # Exact match: "unchanged" must never count as a change.
        self.assertIn("debian_guest_grow_root.stdout | trim == 'changed'", tasks)
        self.assertNotIn("'changed' in debian_guest_grow_root.stdout", tasks)
        # No run in check mode while the script copy is pending.
        self.assertIn("ansible_check_mode and debian_guest_grow_root_script is changed", tasks)
        self.assertIn("register: debian_guest_grow_root_script", tasks)

    def test_script_is_executable_text_with_strict_mode(self):
        text = SCRIPT.read_text()
        self.assertTrue(text.startswith("#!/usr/bin/env bash"))
        self.assertIn("set -euo pipefail", text)
        self.assertTrue(os.access(SCRIPT, os.R_OK))


if __name__ == "__main__":
    unittest.main()
