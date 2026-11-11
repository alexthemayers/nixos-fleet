#!/usr/bin/env python3
"""Refusal-path tests for scripts/updates-*.sh (no live host).

The scripts reach the fleet over SSH, so each test puts shims for ssh, make,
ansible-playbook, curl and sleep first on PATH. The ssh shim answers from
per-test rules and logs every call. The tests assert what the scripts refuse
to do and what they never send: a reboot without CONFIRM=yes, `apt` on a guest
whose gitlab-ce hold is gone, a skipped GitLab stop, a DKMS failure, a prune of
a snapshot that is not pre-update-*.
"""

from __future__ import annotations

import datetime
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"

SHIM = r'''#!@PY@
import json, os, sys

tool = os.path.basename(sys.argv[0])
log = os.environ["SHIM_LOG"]


def record(entry):
    with open(log, "a") as f:
        f.write(json.dumps(entry) + "\n")


if tool == "sleep":
    sys.exit(0)
if tool == "curl":
    record({"tool": "curl", "args": sys.argv[1:]})
    sys.stdout.write("200")
    sys.exit(0)
if tool == "make":
    record({"tool": "make", "args": sys.argv[1:]})
    sys.stdout.write(os.environ.get("SHIM_MAKE_OUT", ""))
    sys.stdout.flush()
    # SHIM_MAKE_RCS: exit codes by call number ("2,0"); the last one repeats.
    rcs = os.environ.get("SHIM_MAKE_RCS")
    if rcs:
        sp = os.environ["SHIM_STATE"]
        st = json.load(open(sp)) if os.path.exists(sp) else {}
        n = st.get("make", 0)
        st["make"] = n + 1
        json.dump(st, open(sp, "w"))
        codes = [int(c) for c in rcs.split(",")]
        sys.exit(codes[min(n, len(codes) - 1)])
    sys.exit(int(os.environ.get("SHIM_MAKE_RC", "0")))
if tool == "ansible-playbook":
    record({"tool": "ansible-playbook", "args": sys.argv[1:]})
    sys.exit(0)

# ssh: skip "-n" and "-o opt", then root@host and the remote command. Like the
# real ssh, read stdin only without -n; otherwise a caller's `while read` loop
# loses its remaining lines.
args = sys.argv[1:]
i = 0
no_stdin = False
while i < len(args) and args[i] in ("-n", "-o"):
    if args[i] == "-n":
        no_stdin = True
        i += 1
    else:
        i += 2
stdin_text = ""
if not no_stdin and not sys.stdin.isatty():
    stdin_text = sys.stdin.read()
host = args[i].split("@", 1)[-1]
cmd = " ".join(args[i + 1:])
record({"tool": "ssh", "host": host, "cmd": cmd, "stdin": stdin_text})

rules = json.load(open(os.environ["SHIM_RULES"]))
state_path = os.environ["SHIM_STATE"]
state = json.load(open(state_path)) if os.path.exists(state_path) else {}
for n, rule in enumerate(rules):
    if rule.get("host", "*") not in ("*", host):
        continue
    if rule["contains"] not in cmd:
        continue
    out = rule.get("stdout", "")
    seq = rule.get("seq")
    if seq is not None:
        used = state.get(str(n), 0)
        out = seq[min(used, len(seq) - 1)]
        state[str(n)] = used + 1
        json.dump(state, open(state_path, "w"))
    sys.stdout.write(out)
    sys.exit(rule.get("rc", 0))
sys.exit(0)
'''

def zfs_list(*names: str) -> str:
    body = "".join(f"ssd/proxmox/storage-pool@{n}\n" for n in names)
    return json.dumps({"exitcode": 0, "exited": 1, "out-data": body})


def zfs_ok() -> str:
    return json.dumps({"exitcode": 0, "exited": 1})


def rule(contains: str, stdout: str = "", rc: int = 0, host: str = "*", seq=None) -> dict:
    out = {"host": host, "contains": contains, "stdout": stdout, "rc": rc}
    if seq is not None:
        out["seq"] = seq
    return out


class ScriptTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = Path(self._tmp.name)
        bindir = self.tmp / "bin"
        bindir.mkdir()
        shim = bindir / "shim.py"
        shim.write_text(SHIM.replace("@PY@", sys.executable), encoding="utf-8")
        shim.chmod(0o755)
        for tool in ("ssh", "make", "ansible-playbook", "curl", "sleep"):
            (bindir / tool).symlink_to(shim)
        self.bindir = bindir
        self.log = self.tmp / "calls.log"
        self.rules_path = self.tmp / "rules.json"
        self.state_path = self.tmp / "state.json"

    def run_script(
        self,
        name: str,
        *args: str,
        rules: list[dict] | None = None,
        env: dict[str, str] | None = None,
    ) -> subprocess.CompletedProcess[str]:
        self.rules_path.write_text(json.dumps(rules or []), encoding="utf-8")
        full = {
            k: v
            for k, v in os.environ.items()
            if k not in {"CONFIRM", "BACKUPS_CONFIRMED", "DKMS_IGNORE", "PROXMOX_HOST"}
        }
        full.update(
            PATH=f"{self.bindir}{os.pathsep}{os.environ['PATH']}",
            SHIM_LOG=str(self.log),
            SHIM_RULES=str(self.rules_path),
            SHIM_STATE=str(self.state_path),
            UPDATES_TIMEOUT_MAX="1",
            UPDATES_POLL_INTERVAL="1",
        )
        full.update(env or {})
        return subprocess.run(
            [str(SCRIPTS / name), *args],
            cwd=ROOT,
            env=full,
            capture_output=True,
            text=True,
            timeout=120,
        )

    def calls(self, tool: str | None = None) -> list[dict]:
        if not self.log.exists():
            return []
        entries = [json.loads(x) for x in self.log.read_text().splitlines()]
        return [e for e in entries if tool is None or e["tool"] == tool]

    def ssh_cmds(self, host: str | None = None) -> list[str]:
        return [
            c["cmd"] for c in self.calls("ssh") if host is None or c["host"] == host
        ]

    def assertNoCmd(self, needle: str) -> None:
        hits = [c for c in self.ssh_cmds() if needle in c]
        self.assertEqual(hits, [], f"unexpected ssh command containing {needle!r}")


class StaticTests(unittest.TestCase):
    def test_no_script_sends_qm_reboot(self) -> None:
        # qm reboot hangs and leaves a lock (VM 110, 2026-11-04). It may be
        # named in a comment, never run.
        for path in sorted(SCRIPTS.glob("updates-*.sh")):
            for n, line in enumerate(path.read_text().splitlines(), 1):
                if line.lstrip().startswith("#"):
                    continue
                self.assertNotIn("qm reboot", line, f"{path.name}:{n}")

    def test_upgrade_is_only_apt_upgrade_tag(self) -> None:
        code = "\n".join(
            line
            for line in (SCRIPTS / "updates-proxmox.sh").read_text().splitlines()
            if not line.lstrip().startswith("#")
        )
        self.assertEqual(code.count("--tags apt_upgrade"), 1)
        self.assertNotIn("--tags packages", code)
        self.assertNotIn("dist-upgrade", code)

    def test_every_script_is_executable_and_strict(self) -> None:
        for path in sorted(SCRIPTS.glob("updates-*.sh")):
            if path.name == "updates-lib.sh":
                continue
            self.assertTrue(os.access(path, os.X_OK), f"{path.name} not executable")
            self.assertIn("set -euo pipefail", path.read_text(), path.name)


class StatusTests(ScriptTest):
    def test_all_reachable_passes(self) -> None:
        proc = self.run_script("updates-status.sh")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(len(self.calls("ssh")), 6)  # five hosts, plus pveversion

    def test_unreachable_host_fails(self) -> None:
        proc = self.run_script(
            "updates-status.sh",
            rules=[rule("apt-get update", rc=255, host="proxmox-gitlab-debian")],
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("UNREACHABLE: proxmox-gitlab-debian", proc.stderr)


class GuestTests(ScriptTest):
    def test_unknown_guest_is_refused_before_any_ssh(self) -> None:
        proc = self.run_script("updates-guest.sh", "xcloud-postgres")
        self.assertEqual(proc.returncode, 64)
        self.assertEqual(self.calls(), [])

    def test_missing_argument_is_usage(self) -> None:
        proc = self.run_script("updates-guest.sh")
        self.assertEqual(proc.returncode, 64)

    def test_gitlab_guest_without_hold_never_runs_apt(self) -> None:
        proc = self.run_script(
            "updates-guest.sh",
            "proxmox-gitlab-debian",
            rules=[rule("apt-mark showhold", stdout="tailscale\n")],
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("gitlab-ce is not held", proc.stderr)
        self.assertNoCmd("apt-get")
        self.assertNoCmd("qm snapshot")

    def test_reboot_is_inside_the_guest_and_verified(self) -> None:
        rules = [
            rule("zfs list", zfs_list(), host="proxmox"),
            rule("/usr/sbin/zfs snapshot", zfs_ok(), host="proxmox"),
            rule("test -f /var/run/reboot-required"),
            rule("cat /proc/sys/kernel/random/boot_id", seq=["boot-a\n", "boot-b\n"]),
            rule("systemctl reboot", rc=255),
            rule("--data-urlencode", '{"data":{"result":[{"value":[1,"1"]}]}}'),
            rule("http_code", "200"),
        ]
        proc = self.run_script(
            "updates-guest.sh", "proxmox-observability-debian", rules=rules
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        cmds = self.ssh_cmds()
        self.assertTrue(
            any("zfs snapshot ssd/proxmox/storage-pool@pre-update-111-" in c for c in cmds)
        )
        self.assertNoCmd("qm snapshot")
        self.assertEqual(
            [c for c in self.ssh_cmds("proxmox-observability-debian") if "reboot" in c and "reboot-required" not in c],
            ["systemctl reboot"],
        )
        self.assertNoCmd("qm reboot")
        self.assertLess(
            next(i for i, c in enumerate(cmds) if "zfs snapshot" in c),
            next(i for i, c in enumerate(cmds) if "apt-get" in c),
            "snapshot must come before apt",
        )

    def test_existing_snapshot_is_not_retaken(self) -> None:
        today = datetime.date.today().isoformat()
        rules = [
            rule("zfs list", zfs_list(f"pre-update-111-{today}"), host="proxmox"),
            rule("test -f /var/run/reboot-required", rc=1),
            rule("--data-urlencode", '{"data":{"result":[{"value":[1,"1"]}]}}'),
            rule("http_code", "200"),
        ]
        proc = self.run_script(
            "updates-guest.sh", "proxmox-observability-debian", rules=rules
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertNoCmd("qm snapshot")
        self.assertNoCmd("zfs snapshot")
        self.assertNoCmd("systemctl reboot")

    def test_runner_stays_stopped_when_apt_fails(self) -> None:
        rules = [
            rule("zfs list", zfs_list(), host="proxmox"),
            rule("/usr/sbin/zfs snapshot", zfs_ok(), host="proxmox"),
            rule("apt-get", rc=100),
        ]
        proc = self.run_script("updates-guest.sh", "proxmox-dev", rules=rules)
        self.assertNotEqual(proc.returncode, 0)
        self.assertNoCmd("systemctl start gitlab-runner")
        self.assertIn("systemctl stop gitlab-runner", self.ssh_cmds("proxmox-dev"))

    # A tailscale upgrade restarts tailscaled under the NFS mounts that require
    # it. 2026-11-08 on VM 109: mounts failed on a MagicDNS miss and Jellyfin,
    # Immich, Paperless and Actual stayed down for 13 minutes.
    def settle_rules(
        self,
        *,
        restarted: bool,
        mounts: bool = True,
        dns_rc: int = 0,
        reboot: bool = False,
    ) -> list[dict]:
        ts = ["inv-a\n", "inv-b\n"] if restarted else ["inv-a\n", "inv-a\n"]
        return [
            rule("zfs list", zfs_list(), host="proxmox"),
            rule("/usr/sbin/zfs snapshot", zfs_ok(), host="proxmox"),
            rule("systemctl show tailscaled", seq=ts),
            rule("test -f /var/run/reboot-required", rc=0 if reboot else 1),
            rule("cat /proc/sys/kernel/random/boot_id", seq=["boot-a\n", "boot-b\n"]),
            rule("systemctl reboot", rc=255),
            rule("x-systemd.requires=tailscaled", rc=0 if mounts else 1),
            rule("getent hosts truenas-scale", rc=dns_rc),
            rule("--data-urlencode", '{"data":{"result":[{"value":[1,"1"]}]}}'),
            rule("http_code", "200"),
        ]

    def settle_stdin(self) -> list[str]:
        return [c["stdin"] for c in self.calls("ssh") if "multi-user.target" in c["stdin"]]

    def test_tailscaled_restart_under_nfs_mounts_is_settled_before_verify(self) -> None:
        proc = self.run_script(
            "updates-guest.sh",
            "proxmox-applications-debian",
            rules=self.settle_rules(restarted=True),
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        scripts = self.settle_stdin()
        self.assertEqual(len(scripts), 1)
        for needle in (
            "/run/user/*/libpod/tmp",
            '"$dir/alive"',
            "pgrep -u",
            "reset-failed",
            "start multi-user.target",
        ):
            self.assertIn(needle, scripts[0])
        cmds = self.ssh_cmds("proxmox-applications-debian")
        order = [
            next(i for i, c in enumerate(cmds) if "apt-get" in c),
            next(i for i, c in enumerate(cmds) if "getent hosts truenas-scale" in c),
            next(i for i, c in enumerate(cmds) if c == "bash -s"),
            next(i for i, c in enumerate(cmds) if "health/ready" in c),
        ]
        self.assertEqual(order, sorted(order), "apt, MagicDNS, settle, then verify")

    def test_no_settle_when_tailscaled_did_not_restart(self) -> None:
        proc = self.run_script(
            "updates-guest.sh",
            "proxmox-applications-debian",
            rules=self.settle_rules(restarted=False),
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.settle_stdin(), [])
        self.assertNoCmd("getent hosts truenas-scale")

    def test_no_settle_without_mounts_that_require_tailscaled(self) -> None:
        # VM 112: multi-user.target would also start the runner that the script
        # keeps stopped on purpose.
        proc = self.run_script(
            "updates-guest.sh",
            "proxmox-applications-debian",
            rules=self.settle_rules(restarted=True, mounts=False),
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.settle_stdin(), [])

    def test_no_settle_after_a_reboot(self) -> None:
        proc = self.run_script(
            "updates-guest.sh",
            "proxmox-applications-debian",
            rules=self.settle_rules(restarted=True, reboot=True),
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.settle_stdin(), [])

    def test_magicdns_never_back_halts_before_starting_anything(self) -> None:
        proc = self.run_script(
            "updates-guest.sh",
            "proxmox-applications-debian",
            rules=self.settle_rules(restarted=True, dns_rc=2),
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("could not settle proxmox-applications-debian", proc.stderr)
        self.assertEqual(self.settle_stdin(), [])
        self.assertNoCmd("health/ready")

    def test_failed_verify_halts_with_the_snapshot_named(self) -> None:
        rules = [
            rule("zfs list", zfs_list(), host="proxmox"),
            rule("/usr/sbin/zfs snapshot", zfs_ok(), host="proxmox"),
            rule("test -f /var/run/reboot-required", rc=1),
            rule("http_code", "503"),
        ]
        proc = self.run_script(
            "updates-guest.sh", "proxmox-observability-debian", rules=rules
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("verify failed on proxmox-observability-debian", proc.stderr)
        self.assertIn("pre-update-", proc.stderr)


class SnapshotTests(ScriptTest):
    def run_snapshots(self, cmd: str) -> subprocess.CompletedProcess[str]:
        return self.run_script(
            "updates-snapshots.sh",
            cmd,
            rules=[
                rule(
                    "zfs list",
                    zfs_list(
                        "pre-update-2026-10-01",
                        "pre-update-2026-11-05",
                        "pre-update-hv-2026-10-20",
                        "pre-update-nodate",
                        "manual-keep",
                    ),
                    host="proxmox",
                ),
                rule("/usr/sbin/zfs destroy", zfs_ok(), host="proxmox"),
            ],
            env={"UPDATES_TODAY": "2026-11-08"},
        )

    def test_prune_deletes_only_old_dated_pre_update_snapshots(self) -> None:
        proc = self.run_snapshots("prune")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        deleted = sorted(c for c in self.ssh_cmds() if "zfs destroy" in c)
        self.assertEqual(
            deleted,
            [
                "qm guest exec 100 -- /usr/sbin/zfs destroy ssd/proxmox/storage-pool@pre-update-2026-10-01",
                "qm guest exec 100 -- /usr/sbin/zfs destroy ssd/proxmox/storage-pool@pre-update-hv-2026-10-20",
            ],
        )
        self.assertNoCmd("manual-keep")
        self.assertNoCmd("pre-update-nodate")
        self.assertNoCmd("pre-update-2026-11-05")

    def test_list_never_deletes(self) -> None:
        proc = self.run_snapshots("list")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertNoCmd("delsnapshot")
        self.assertNoCmd("zfs destroy")
        self.assertIn("storage-pool  pre-update-2026-10-01", proc.stdout)
        self.assertNotIn("manual-keep", proc.stdout)

    def test_unknown_command_is_usage(self) -> None:
        proc = self.run_script("updates-snapshots.sh", "wipe")
        self.assertEqual(proc.returncode, 64)
        self.assertEqual(self.calls(), [])


class ProxmoxTests(ScriptTest):
    GOOD_DKMS = (
        "r8125/9.013.02, 6.8.12-1-pve, x86_64: installed\n"
        "r8125/9.013.02, 7.0.14-28-pve, x86_64: installed\n"
    )

    def gate_rules(self, dkms: str, audit: str = "", initrd_rc: int = 0) -> list[dict]:
        return [
            rule("ls -1 /lib/modules", "7.0.14-28-pve\n"),
            rule("uname -r", "6.8.12-1-pve\n"),
            rule("dpkg --audit", audit),
            rule("dkms status", dkms),
            rule("test -f /boot/initrd.img-", rc=initrd_rc),
        ]

    def test_unknown_step_is_usage(self) -> None:
        proc = self.run_script("updates-proxmox.sh", "dist-upgrade")
        self.assertEqual(proc.returncode, 64)
        self.assertEqual(self.calls(), [])

    def test_check_runs_the_host_check(self) -> None:
        proc = self.run_script("updates-proxmox.sh", "check")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.calls("make")[0]["args"], ["proxmox-host-check"])

    def test_outage_steps_need_confirm_before_any_ssh(self) -> None:
        for step in ("shutdown-guests", "shutdown-truenas", "reboot"):
            with self.subTest(step=step):
                self.log.unlink(missing_ok=True)
                proc = self.run_script("updates-proxmox.sh", step)
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn("needs CONFIRM=yes", proc.stderr)
                self.assertEqual(self.calls(), [])

    def test_confirm_must_be_exactly_yes(self) -> None:
        proc = self.run_script("updates-proxmox.sh", "reboot", env={"CONFIRM": "true"})
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls(), [])

    def test_reboot_refused_while_a_vm_runs(self) -> None:
        proc = self.run_script(
            "updates-proxmox.sh",
            "reboot",
            rules=[rule("qm status 112", "status: running\n", host="proxmox")],
            env={"CONFIRM": "yes"},
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("VM 112 is still running", proc.stderr)
        self.assertNotIn("reboot", self.ssh_cmds())

    def test_reboot_sends_one_reboot_and_waits_for_a_new_boot(self) -> None:
        proc = self.run_script(
            "updates-proxmox.sh",
            "reboot",
            rules=[
                rule("qm status", "status: stopped\n", host="proxmox"),
                rule("cat /proc/sys/kernel/random/boot_id", seq=["a\n", "b\n"]),
                rule("reboot", rc=255),
            ],
            env={"CONFIRM": "yes"},
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.ssh_cmds().count("reboot"), 1)

    def test_shutdown_guests_goes_in_reverse_order_and_spares_truenas(self) -> None:
        proc = self.run_script(
            "updates-proxmox.sh",
            "shutdown-guests",
            rules=[
                # Four reads in the shutdown loop, then four in require_stopped.
                rule(
                    "qm status",
                    host="proxmox",
                    seq=["status: running\n"] * 4 + ["status: stopped\n"] * 4,
                ),
            ],
            env={"CONFIRM": "yes"},
        )
        shutdowns = [c for c in self.ssh_cmds() if "qm shutdown" in c]
        self.assertEqual(
            shutdowns,
            [f"qm shutdown {v} --timeout 120" for v in (112, 111, 110, 109)],
            proc.stderr,
        )
        self.assertNoCmd("qm shutdown 100")

    def test_upgrade_refused_without_todays_snapshots(self) -> None:
        proc = self.run_script(
            "updates-proxmox.sh",
            "upgrade",
            rules=[rule("zfs list", zfs_list(), host="proxmox")],
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("pre-update-hv-", proc.stderr)
        self.assertEqual(self.calls("ansible-playbook"), [])

    def test_upgrade_runs_only_the_apt_upgrade_tag(self) -> None:
        today = datetime.date.today().isoformat()
        proc = self.run_script(
            "updates-proxmox.sh",
            "upgrade",
            rules=[
                rule(
                    "zfs list",
                    zfs_list(f"pre-update-hv-{today}"),
                    host="proxmox",
                )
            ],
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        args = self.calls("ansible-playbook")[0]["args"]
        self.assertEqual(args[args.index("--tags") + 1], "apt_upgrade")
        self.assertEqual(args.count("--tags"), 1)

    def test_dkms_gate_passes_when_everything_is_installed(self) -> None:
        proc = self.run_script("updates-proxmox.sh", "dkms-gate", rules=self.gate_rules(self.GOOD_DKMS))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("DKMS gate passed", proc.stdout)

    def test_dkms_gate_fails_on_a_module_that_did_not_build(self) -> None:
        dkms = self.GOOD_DKMS + (
            "i915-sriov-dkms/2025.07.22, 6.8.12-1-pve, x86_64: installed\n"
            "i915-sriov-dkms/2025.07.22, 7.0.14-28-pve, x86_64: built\n"
        )
        proc = self.run_script("updates-proxmox.sh", "dkms-gate", rules=self.gate_rules(dkms))
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("DKMS gate failed", proc.stderr)
        self.assertIn("i915-sriov-dkms is not installed for 7.0.14-28-pve", proc.stderr)

    def test_dkms_gate_fails_on_a_module_only_built_for_the_old_kernel(self) -> None:
        dkms = "r8125/9.013.02, 6.8.12-1-pve, x86_64: installed\n"
        proc = self.run_script("updates-proxmox.sh", "dkms-gate", rules=self.gate_rules(dkms))
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("r8125 is not installed for 7.0.14-28-pve", proc.stderr)

    def test_dkms_ignore_skips_only_the_named_module(self) -> None:
        dkms = self.GOOD_DKMS + "i915-sriov-dkms/2025.07.22, 7.0.14-28-pve, x86_64: built\n"
        proc = self.run_script(
            "updates-proxmox.sh",
            "dkms-gate",
            rules=self.gate_rules(dkms),
            env={"DKMS_IGNORE": "i915-sriov-dkms"},
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ignoring DKMS module i915-sriov-dkms", proc.stdout)
        # r8125 is not ignored, so breaking it still fails.
        broken = "r8125/9.013.02, 7.0.14-28-pve, x86_64: built\n"
        proc = self.run_script(
            "updates-proxmox.sh",
            "dkms-gate",
            rules=self.gate_rules(broken),
            env={"DKMS_IGNORE": "i915-sriov-dkms"},
        )
        self.assertNotEqual(proc.returncode, 0)

    def test_dkms_gate_fails_on_dpkg_audit_output(self) -> None:
        proc = self.run_script(
            "updates-proxmox.sh",
            "dkms-gate",
            rules=self.gate_rules(self.GOOD_DKMS, audit="proxmox-kernel is half-configured\n"),
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("dpkg --audit is not empty", proc.stderr)

    def test_dkms_gate_fails_without_an_initrd(self) -> None:
        proc = self.run_script(
            "updates-proxmox.sh", "dkms-gate", rules=self.gate_rules(self.GOOD_DKMS, initrd_rc=1)
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("no /boot/initrd.img-7.0.14-28-pve", proc.stderr)

    def test_verify_refuses_a_stale_running_kernel(self) -> None:
        proc = self.run_script(
            "updates-proxmox.sh",
            "verify",
            rules=[
                rule("ls -1 /lib/modules", "7.0.14-28-pve\n"),
                rule("uname -r", "6.8.12-1-pve\n"),
            ],
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("is not the newest installed", proc.stderr)

    def test_verify_counts_vfs_on_the_pf_not_netdevs(self) -> None:
        # 11 netdevs is what a healthy host shows with five VFs passed through.
        proc = self.run_script(
            "updates-proxmox.sh",
            "verify",
            rules=[
                rule("ls -1 /lib/modules", "7.0.14-28-pve\n"),
                rule("uname -r", "7.0.14-28-pve\n"),
                rule("sriov_numvfs", "11\n"),
            ],
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("expected 16 SR-IOV VFs, found 11", proc.stderr)
        self.assertNoCmd("ip -br link")

    def test_verify_refuses_a_destroyed_vm_that_came_back(self) -> None:
        listing = (
            "VMID NAME STATUS\n"
            "100 truenas-scale running\n109 a running\n110 b running\n"
            "111 c running\n112 d running\n101 old stopped\n"
        )
        proc = self.run_script(
            "updates-proxmox.sh",
            "verify",
            rules=[
                rule("ls -1 /lib/modules", "7.0.14-28-pve\n"),
                rule("uname -r", "7.0.14-28-pve\n"),
                rule("sriov_numvfs", "16\n"),
                rule("lspci", "Kernel driver in use: vfio-pci\n"),
                rule("qm list", listing),
            ],
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("VM 101 exists", proc.stderr)


class GitlabTests(ScriptTest):
    def host_vars(self, version: str) -> str:
        path = self.tmp / "host_vars.yml"
        path.write_text(f"debian_guest_gitlab_version: {version}\n", encoding="utf-8")
        return str(path)

    def rules(self, installed: str = "19.0.4-ce.0", holds: str = "gitlab-ce\n") -> list[dict]:
        return [
            rule("dpkg-query", installed),
            rule("apt-mark showhold", holds),
            rule("http_code", "200"),
            rule("gitlab-rails runner", "UNFINISHED=0\n"),
        ]

    def gl(self, version: str, *, pinned: str | None = None, confirmed: bool = True, **kw):
        env = {"UPDATES_GITLAB_HOST_VARS": self.host_vars(pinned or version)}
        if confirmed:
            env["BACKUPS_CONFIRMED"] = "yes"
        return self.run_script(
            "updates-gitlab.sh", version, rules=self.rules(**kw), env=env
        )

    def test_bad_version_is_usage(self) -> None:
        for bad in ("19.2", "19.2.10", "latest", "19.2.10-ee.0"):
            with self.subTest(bad=bad):
                proc = self.run_script("updates-gitlab.sh", bad)
                self.assertEqual(proc.returncode, 64)
        self.assertEqual(self.calls(), [])

    def test_refuses_when_host_vars_pin_another_version(self) -> None:
        proc = self.gl("19.2.10-ce.0", pinned="19.0.4-ce.0")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("host_vars pins 19.0.4-ce.0", proc.stderr)
        self.assertEqual(self.calls("make"), [])

    def test_refuses_to_skip_a_required_stop(self) -> None:
        proc = self.gl("19.5.3-ce.0")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("next required stop is 19.2, not 19.5", proc.stderr)
        self.assertEqual(self.calls("make"), [])
        self.assertNoCmd("apt-mark unhold")

    def test_refuses_a_non_stop_minor(self) -> None:
        proc = self.gl("19.1.4-ce.0")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("next required stop is 19.2, not 19.1", proc.stderr)

    def test_refuses_a_downgrade(self) -> None:
        proc = self.gl("19.2.4-ce.0", installed="19.2.10-ce.0")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("older than the installed", proc.stderr)

    def test_refuses_an_unknown_major(self) -> None:
        proc = self.gl("20.2.1-ce.0", installed="19.11.2-ce.0")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("no upgrade path recorded", proc.stderr)

    def test_refuses_when_the_hold_is_missing(self) -> None:
        proc = self.gl("19.2.10-ce.0", holds="tailscale\n")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("gitlab-ce is not held", proc.stderr)
        self.assertEqual(self.calls("make"), [])
        self.assertNoCmd("apt-mark unhold")

    def test_refuses_without_confirmed_backups(self) -> None:
        proc = self.gl("19.2.10-ce.0", confirmed=False)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("BACKUPS_CONFIRMED=yes", proc.stderr)
        self.assertEqual(self.calls("make"), [])
        self.assertNoCmd("apt-mark unhold")

    def test_next_stop_runs_unhold_deploy_hold_in_order(self) -> None:
        proc = self.gl("19.2.10-ce.0")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(
            self.calls("make")[0]["args"],
            ["deploy-debian-gitlab", "ANSIBLE_ARGS=--tags gitlab"],
        )
        order = [c["tool"] + ":" + c.get("cmd", " ".join(c.get("args", []))) for c in self.calls()]
        unhold = next(i for i, c in enumerate(order) if "apt-mark unhold gitlab-ce" in c)
        deploy = next(i for i, c in enumerate(order) if c.startswith("make:deploy-debian-gitlab"))
        hold = max(i for i, c in enumerate(order) if c.endswith("apt-mark hold gitlab-ce"))
        self.assertLess(unhold, deploy)
        self.assertLess(deploy, hold)

    def test_patch_of_the_current_minor_is_allowed(self) -> None:
        proc = self.gl("19.0.11-ce.0")
        self.assertEqual(proc.returncode, 0, proc.stderr)

    def test_hold_is_restored_when_the_deploy_fails(self) -> None:
        proc = self.run_script(
            "updates-gitlab.sh",
            "19.2.10-ce.0",
            rules=self.rules(),
            env={
                "UPDATES_GITLAB_HOST_VARS": self.host_vars("19.2.10-ce.0"),
                "BACKUPS_CONFIRMED": "yes",
                "SHIM_MAKE_RC": "2",
            },
        )
        self.assertNotEqual(proc.returncode, 0)
        cmds = self.ssh_cmds("proxmox-gitlab-debian")
        self.assertIn("apt-mark unhold gitlab-ce", cmds)
        self.assertEqual(cmds[-1], "apt-mark hold gitlab-ce")

    # The migrations commit, then releasing the advisory lock fails through
    # PgBouncer in transaction mode and reconfigure aborts. A retry with
    # nothing left to migrate finishes it. Real on both stops, 2026-11-08.
    LOCK = "ActiveRecord::ConcurrentMigrationError\n Failed to release advisory lock\n"

    def status(self, up: int, down: int) -> str:
        rows = [f" up     2026010100{n:04d}  Migration{n}" for n in range(up)]
        rows += [f" down   2026020100{n:04d}  Pending{n}" for n in range(down)]
        return "\n".join(["Database: main", "", "Status  Migration ID  Name"] + rows) + "\n"

    def gl_retry(self, *, make_out: str, make_rcs: str, status_rule: dict | None):
        rules = self.rules()
        if status_rule is not None:
            rules.append(status_rule)
        return self.run_script(
            "updates-gitlab.sh",
            "19.2.10-ce.0",
            rules=rules,
            env={
                "UPDATES_GITLAB_HOST_VARS": self.host_vars("19.2.10-ce.0"),
                "BACKUPS_CONFIRMED": "yes",
                "SHIM_MAKE_OUT": make_out,
                "SHIM_MAKE_RCS": make_rcs,
            },
        )

    def test_lock_release_failure_with_nothing_pending_is_retried_once(self) -> None:
        proc = self.gl_retry(
            make_out=self.LOCK,
            make_rcs="2,0",
            status_rule=rule("gitlab-rake db:migrate:status", self.status(40, 0)),
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(len(self.calls("make")), 2)
        self.assertIn("Retrying once", proc.stdout)
        self.assertEqual(self.ssh_cmds("proxmox-gitlab-debian")[-1], "apt-mark hold gitlab-ce")

    def test_lock_release_failure_is_retried_only_once(self) -> None:
        proc = self.gl_retry(
            make_out=self.LOCK,
            make_rcs="2,2",
            status_rule=rule("gitlab-rake db:migrate:status", self.status(40, 0)),
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(len(self.calls("make")), 2)
        self.assertIn("failed again after the retry", proc.stderr)
        self.assertEqual(self.ssh_cmds("proxmox-gitlab-debian")[-1], "apt-mark hold gitlab-ce")

    def test_no_retry_while_a_schema_migration_is_pending(self) -> None:
        proc = self.gl_retry(
            make_out=self.LOCK,
            make_rcs="2,0",
            status_rule=rule("gitlab-rake db:migrate:status", self.status(40, 2)),
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(len(self.calls("make")), 1)

    def test_no_retry_when_the_status_check_fails(self) -> None:
        proc = self.gl_retry(
            make_out=self.LOCK,
            make_rcs="2,0",
            status_rule=rule("gitlab-rake db:migrate:status", self.status(40, 0), rc=1),
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(len(self.calls("make")), 1)

    def test_no_retry_on_an_empty_status_listing(self) -> None:
        # Zero `down` rows over an empty listing is not an all-clear.
        proc = self.gl_retry(
            make_out=self.LOCK,
            make_rcs="2,0",
            status_rule=rule("gitlab-rake db:migrate:status", ""),
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(len(self.calls("make")), 1)

    def test_no_retry_for_any_other_failure(self) -> None:
        proc = self.gl_retry(
            make_out="fatal: unreachable\n",
            make_rcs="2,0",
            status_rule=rule("gitlab-rake db:migrate:status", self.status(40, 0)),
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(len(self.calls("make")), 1)
        self.assertNoCmd("gitlab-rake db:migrate:status")
        self.assertEqual(self.ssh_cmds("proxmox-gitlab-debian")[-1], "apt-mark hold gitlab-ce")

    def test_unfinished_migrations_halt_the_stop(self) -> None:
        rules = self.rules()
        rules[3] = rule("gitlab-rails runner", "UNFINISHED=3\n")
        proc = self.run_script(
            "updates-gitlab.sh",
            "19.2.10-ce.0",
            rules=rules,
            env={
                "UPDATES_GITLAB_HOST_VARS": self.host_vars("19.2.10-ce.0"),
                "BACKUPS_CONFIRMED": "yes",
            },
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("background migrations are not finished", proc.stderr)
        self.assertEqual(self.ssh_cmds("proxmox-gitlab-debian")[-1], "apt-mark hold gitlab-ce")

    def test_not_ready_halts_the_stop(self) -> None:
        rules = self.rules()
        rules[2] = rule("http_code", "502")
        proc = self.run_script(
            "updates-gitlab.sh",
            "19.2.10-ce.0",
            rules=rules,
            env={
                "UPDATES_GITLAB_HOST_VARS": self.host_vars("19.2.10-ce.0"),
                "BACKUPS_CONFIRMED": "yes",
            },
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("GitLab is not ready", proc.stderr)
        self.assertNoCmd("gitlab-rails runner")


if __name__ == "__main__":
    raise SystemExit(unittest.main(verbosity=2))
