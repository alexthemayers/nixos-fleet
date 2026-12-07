#!/usr/bin/env bash
# Quarterly hypervisor window, one gated step per subcommand.
#
#   ./scripts/updates-proxmox.sh check
#   ./scripts/updates-proxmox.sh upgrade
#   ./scripts/updates-proxmox.sh dkms-gate
#   CONFIRM=yes ./scripts/updates-proxmox.sh shutdown-guests
#   CONFIRM=yes ./scripts/updates-proxmox.sh reboot
#   ./scripts/updates-proxmox.sh start-guests
#   ./scripts/updates-proxmox.sh verify
#
# Nothing here reboots or stops the container without CONFIRM=yes, and `upgrade` is
# only ever `--tags apt_upgrade` (never a tag that includes the packages role).
# The whole fleet is down for 10 to 12 minutes while this runs. Halts on the
# first failure: no rollback, no next step.
# docs/runbooks/updates.md, docs/services/proxmox-host.md.
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck source=scripts/updates-lib.sh
. scripts/updates-lib.sh

VF_COUNT=16

usage() {
	echo "usage: $0 check | upgrade | dkms-gate | shutdown-guests | reboot | start-guests | verify" >&2
	exit 64
}

need_confirm() {
	[ "${CONFIRM:-}" = yes ] || die "$1 needs CONFIRM=yes (full outage; docs/runbooks/updates.md)"
}

container_running() {
	rsh "$PROXMOX_HOST" "systemctl is-active --quiet systemd-nspawn@proxmox"
}

require_stopped() {
	if container_running; then
		die "the proxmox container is still running"
	fi
}

newest_kernel() {
	rsh "$PROXMOX_HOST" "ls -1 /lib/modules | sort -V | tail -1"
}

cmd_check() {
	make proxmox-host-check
}

cmd_upgrade() {
	(cd ansible && ansible-playbook -i inventory/proxmox.ini proxmox.yml --tags apt_upgrade)
	echo "Upgrade done. Do not reboot yet: run make updates-proxmox CMD=dkms-gate."
}

# dkms-gate: every DKMS module installed for the newest kernel, dpkg clean,
# and the newest kernel has an initrd and a grub entry. A DKMS failure aborts
# the kernel postinst and leaves a grub entry with no initrd; there is no
# console to recover from. DKMS_IGNORE="mod ..." skips a module that is
# unused, loudly (the runbook allows it with a note in the log).
cmd_dkms_gate() {
	local newest audit status line mod bad=0 ignored ok

	newest=$(newest_kernel)
	[ -n "$newest" ] || die "no kernel found in /lib/modules"
	echo "newest installed kernel: $newest (running: $(rsh "$PROXMOX_HOST" "uname -r"))"

	audit=$(rsh "$PROXMOX_HOST" "dpkg --audit")
	if [ -n "$audit" ]; then
		echo "FAIL dpkg --audit is not empty:" >&2
		echo "$audit" >&2
		bad=1
	fi

	status=$(rsh "$PROXMOX_HOST" "dkms status")
	mods=""
	while IFS= read -r line; do
		[ -n "$line" ] || continue
		mod=${line%%[/,]*}
		case " $mods " in
		*" $mod "*) ;;
		*) mods="$mods $mod" ;;
		esac
	done <<EOF
$status
EOF

	for mod in $mods; do
		ignored=0
		for skip in ${DKMS_IGNORE:-}; do
			[ "$skip" = "$mod" ] && ignored=1
		done
		if [ "$ignored" -eq 1 ]; then
			echo "NOTE ignoring DKMS module $mod (DKMS_IGNORE); say so in the log"
			continue
		fi
		ok=0
		while IFS= read -r line; do
			case "$line" in
			"$mod"[/,]*)
				case "$line" in
				*"$newest"*": installed") ok=1 ;;
				esac
				;;
			esac
		done <<EOF
$status
EOF
		if [ "$ok" -eq 1 ]; then
			echo "ok: dkms $mod installed for $newest"
		else
			echo "FAIL dkms $mod is not installed for $newest" >&2
			bad=1
		fi
	done

	rsh "$PROXMOX_HOST" "test -f /boot/vmlinuz-$newest" || {
		echo "FAIL no /boot/vmlinuz-$newest" >&2
		bad=1
	}
	rsh "$PROXMOX_HOST" "test -f /boot/initrd.img-$newest" || {
		echo "FAIL no /boot/initrd.img-$newest" >&2
		bad=1
	}
	rsh "$PROXMOX_HOST" "grep -q '$newest' /boot/grub/grub.cfg" || {
		echo "FAIL no grub entry for $newest" >&2
		bad=1
	}

	[ "$bad" -eq 0 ] || die "DKMS gate failed. Do not reboot. Fix it or finish with the dkms hook disabled and say so."
	echo "OK: DKMS gate passed for $newest. The previous kernel stays installed."
}

cmd_shutdown_guests() {
	need_confirm shutdown-guests
	echo "stopping the proxmox container"
	rsh "$PROXMOX_HOST" "systemctl stop systemd-nspawn@proxmox" || die "the container did not stop. Halted."
	require_stopped
	echo "OK: the container stopped."
}

cmd_reboot() {
	local before
	need_confirm reboot
	require_stopped
	before=$(boot_id "$PROXMOX_HOST")
	echo "rebooting $PROXMOX_HOST"
	# ssh drops while the host goes down; that is expected.
	rsh "$PROXMOX_HOST" "reboot" || true
	poll "$(cap 900)" "$PROXMOX_HOST back with a new boot id" boot_changed "$PROXMOX_HOST" "$before" ||
		die "$PROXMOX_HOST did not come back. There is no console: check the router and the host."
	# SSH answers before boot is done (tailscaled, the container): wait for it.
	poll "$(cap 600)" "$PROXMOX_HOST finished booting" host_booted ||
		die "$PROXMOX_HOST did not finish booting: systemctl list-jobs on the host."
	echo "OK: host is back. The container starts on its own; if it is not up, run start-guests."
}

# host_booted: boot finished, whether or not some unit failed.
host_booted() {
	case "$(rsh "$PROXMOX_HOST" "systemctl is-system-running --wait" 2>/dev/null)" in
	running | degraded) return 0 ;;
	*) return 1 ;;
	esac
}

pools_online() {
	local out
	out=$(rsh "$PROXMOX_HOST" "zpool list -H -o name,health") || return 1
	printf '%s\n' "$out" | grep -Fx "$(printf 'hdd\tONLINE')" >/dev/null &&
		printf '%s\n' "$out" | grep -Fx "$(printf 'ssd\tONLINE')" >/dev/null
}

# start-guests: start the container if it is not running, once the pools are online.
cmd_start_guests() {
	pools_online || die "the hdd and ssd pools are not both ONLINE. Container not started."
	if container_running; then
		echo "the proxmox container is already running"
	else
		rsh "$PROXMOX_HOST" "systemctl start systemd-nspawn@proxmox"
		echo "started the proxmox container"
	fi
}

prom_igpu_bound() {
	local out
	out=$(rsh "$PROXMOX_HOST" "curl -s --max-time 10 --data-urlencode 'query=node_hardware_pci_driver_bound{device_name=\"igpu\"}' localhost:9090/api/v1/query") || return 1
	case "$out" in
	*'"1"]'*) return 0 ;;
	*) return 1 ;;
	esac
}

cmd_verify() {
	local newest running vfs list vmid igpu
	newest=$(newest_kernel)
	running=$(rsh "$PROXMOX_HOST" "uname -r")
	[ "$running" = "$newest" ] || die "running kernel $running is not the newest installed $newest"
	echo "ok: running kernel $running"
	rsh "$PROXMOX_HOST" "pveversion"

	# The PF's own count.
	vfs=$(rsh "$PROXMOX_HOST" "cat /sys/class/net/enp2s0f0np0/device/sriov_numvfs" || true)
	[ "$vfs" = "$VF_COUNT" ] || die "expected $VF_COUNT SR-IOV VFs, found ${vfs:-none}"
	echo "ok: $vfs SR-IOV VFs"

	igpu=$(rsh "$PROXMOX_HOST" "lspci -nnk -s 00:02.0")
	case "$igpu" in
	*"Kernel driver in use: xe"*) ;;
	*) die "the iGPU is not on the xe driver" ;;
	esac
	echo "ok: iGPU on xe"

	list=$(rsh "$PROXMOX_HOST" "qm list" | awk 'NR > 1 { print $1, $3 }')
	for vmid in 101 102 103 106 107 109 110 111 112; do
		if printf '%s\n' "$list" | awk -v id="$vmid" '$1 == id { found = 1 } END { exit !found }'; then
			die "VM $vmid exists; it was destroyed and must not come back"
		fi
	done
	pools_online || die "the hdd and ssd pools are not both ONLINE"
	echo "ok: retired VMs absent, pools online"

	poll "$(cap 600)" "the proxmox container is up with no failed units" container_ok ||
		die "the proxmox container is down or has failed units. Halted."

	poll "$(cap 180)" 'node_hardware_pci_driver_bound{device_name="igpu"} = 1' prom_igpu_bound ||
		die "node_hardware_pci_driver_bound for the iGPU is not 1"
	echo "OK: hypervisor verified. Also look at the fleet-hardware dashboard."
}

[ "$#" -eq 1 ] || usage
case "$1" in
check) cmd_check ;;
upgrade) cmd_upgrade ;;
dkms-gate) cmd_dkms_gate ;;
shutdown-guests) cmd_shutdown_guests ;;
reboot) cmd_reboot ;;
start-guests) cmd_start_guests ;;
verify) cmd_verify ;;
*) usage ;;
esac
