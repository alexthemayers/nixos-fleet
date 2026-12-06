# Proxmox host hard reset

Symptom: instant power-cut style reboot, no panic, no OOM, no shutdown in the
journal. Root cause so far (2026-09-04, 09-07): an Arrow Lake-S SoC fault
after a thermal soak (90 °C+), recorded by firmware in ACPI BERT.

> - Read `/dev/mem` read-only only. Decode the BERT record before the next
>   clean reboot, which clears it.
> - BIOS and power-profile changes need a maintenance window.

1. Confirm: `journalctl -k -b | grep -iE 'BERT|hardware error'`.
   `Total records found: N>0` means a firmware-recorded fatal error
   (alert `ProxmoxHardwareErrorBERT`). The kernel skips the record because the
   firmware leaves the "data valid" bit unset, so dump the Boot Error Region
   (address at BERT offset 40, length at 36) from `/dev/mem` to a file. CPER
   GUID `8f87f311-…` is an Intel SoC CrashLog: a platform fault, not a kernel
   bug.
2. Context: Grafana `fleet-hardware` (package temp, throttling, memory
   pressure, EDAC/MCE/AER).
3. Recover: `zpool status` (both pools ONLINE), then `qm list` and
   `systemctl status systemd-nspawn@proxmox`; start what is down
   (`make updates-proxmox CMD=start-guests`).
4. Mitigate: BIOS F10 or later (`ProxmoxBIOSOutdated`), Intel Default/Baseline
   power profile, then DDR5 at 5200 MT/s or better case airflow if it recurs.
