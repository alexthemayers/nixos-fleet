# Proxmox BIOS F10 (B860I AORUS PRO ICE)

Flash Gigabyte `B860I AORUS PRO ICE` from AMI `F6` to `F10` and set
BIOS options for a stable Proxmox + KVM + VFIO + SR-IOV hypervisor.

> Warnings
>
> - Flashing BIOS can brick the board if power drops mid-write. Use a UPS
>   or known-good PSU; do not interrupt Q-Flash / Q-Flash Plus.
> - Gigabyte recommends Load Optimized Defaults after every flash. Expect
>   every virt, power, memory, and boot option below to need re-entry.
> - This host has no usable local console once the iGPU is vfio-bound.
>   Confirm IPMI-less access (SSH / PVE UI on another NIC path) before
>   you leave BIOS. Prefer a temporary display on HDMI/DP during the
>   flash window.
> - Do not flash `F10a` or `F10b` thinking they are newer than `F10`.
>   Letter-suffix builds predate the plain `F10` drop (see Why F10).
> - Hypervisor reboot restarts every guest. Schedule a maintenance
>   window; TrueNAS NFS race after reboot is covered in
>   [proxmox-hardware-crash.md](proxmox-hardware-crash.md).

Host context: `proxmox` (`192.168.3.100`), Debian/Proxmox VE, Core Ultra 5
225 (Arrow Lake-S, 6P+4E, no SMT), ~94–96 GiB DDR5 at ~95% commit, full
iGPU passthrough of `8086:7d67` at `0000:00:02.0` to VM 109, X710 SR-IOV
(16 VFs), disk passthrough to TrueNAS VM 100. Crash history and triage:
[proxmox-hardware-crash.md](proxmox-hardware-crash.md). Host inventory:
[proxmox-host.md](../services/proxmox-host.md). iGPU role:
[igpu_passthrough README](../../ansible/roles/igpu_passthrough/README.md).
Monitoring ADR:
[2026-09-07-hardware-and-vfio-monitoring.md](../adr/2026-09-07-hardware-and-vfio-monitoring.md).

Menu paths below follow Gigabyte's Intel 800 Series BIOS Setup Guide.
Exact labels can differ by board and F10 revision — use Option Search
(`Alt-F`) when a name is missing, and do not invent settings that are
absent on this Mini-ITX SKU.

## Why F10

Official release notes for this board
([Gigabyte support](https://www.gigabyte.com/us/Motherboard/B860I-AORUS-PRO-ICE/support),
[AORUS BIOS](https://www.aorus.com/motherboards/b860i-aorus-pro-ice/support/bios)):

| Version | Date | What Gigabyte states (verbatim themes) | Microcode / virt relevance |
|---------|------|----------------------------------------|----------------------------|
| F6 | 2025-03-12 | Intel MR1; uCode `m_82_c0662_00000116` | Previous production BIOS (pre-2026-11-07); early Arrow Lake-S microcode (`0x11a` observed live). Linked to SoC CrashLog / BERT after heat soak. |
| F7c / F7h / F7 | 2025-05 → 2025-09 | Memory compatibility; F7 enables Pre-boot DMA Protection, **VT-d**, and IOMMU Pre-boot **as default** | VT-d default is good for passthrough; still older uCode than F8/F9. |
| F8 | 2025-12-01 | uCode `m_82_c0662_0000011B`; MRC / CSME / GOP / RST bumps; Secure Boot **enabled as system default** | First drop the crash runbook treated as the floor (`>= F8`). Re-check Secure Boot after flash. |
| F9 | 2026-02-02 | CPU microcode **121**; SIC / CSME / GOP / RST updates | Last release that publishes an explicit microcode number. Prefer F10 over stopping here. |
| F10a | 2026-04-28 | HUDIMM; memory compatibility | Suffix build **older** than F10. |
| F10b | 2026-05-29 | D5 Single Boost; gaming responsiveness | Gaming-oriented; suffix build **older** than F10. Skip for a 24/7 hypervisor. |
| **F10** | **2026-06-11** | Checksum `49C8`; **"Improve system security and stability."** | Live on `proxmox` since 2026-11-07. Observed microcode **`0x121`** (same digit F9 published). |

**Required for this fleet:** plain **F10** (not F10a/F10b). Verified
2026-11-07: `bios_version=F10`, `node_cpu_microcode_info` `0x121`,
IOMMU on, iGPU `vfio-pci`, 16 X710 VFs. Gigabyte does not publish
Arrow Lake errata text in these notes — keep microcode on the host
doc when it changes.

## Flash

Prefer in-Setup **Q-Flash** while the machine still POSTs on F6 (you
can see the screen). Use **Q-Flash Plus** only if POST fails or you
need an offline flash.

### Prepare

1. Download **F10** for `B860I AORUS PRO ICE` only from Gigabyte/AORUS
   support (links above). Checksum **49C8** per the release note.
2. Unzip on a FAT32/exFAT USB stick.
3. Photograph or note current BIOS settings (especially VT-d, iGPU,
   memory profile, AC BACK, power limits). F10 will not preserve them
   once you Load Optimized Defaults.
4. Drain guests cleanly if the window allows; otherwise expect the
   NFS start race in
   [proxmox-hardware-crash.md](proxmox-hardware-crash.md) §4.

### Q-Flash (preferred)

1. Plug the USB stick into a rear USB port.
2. Reboot. At the Gigabyte logo press `Del` (Setup) or `F8` (Q-Flash
   direct) —
   [board manual](https://download.gigabyte.com/FileList/Manual/mb_manual_b860i-aorus-pro-ice_1003_e.pdf).
3. In Q-Flash choose **Update BIOS**, select the F10 image for this
   exact model, confirm.
4. Do not power off. Gigabyte warns the board may reboot and sit blank
   for tens of seconds while ME/memory train; wait for POST.
5. Enter Setup (`Del`). **Save & Exit → Load Optimized Defaults**, then
   apply the checklist below before the final Save & Exit.

### Q-Flash Plus (offline)

This Mini-ITX board has a dedicated red USB 3.2 Gen 2 Type-A **Q-Flash
Plus** port and button on the rear I/O
([product page](https://www.gigabyte.com/Motherboard/B860I-AORUS-PRO-ICE),
[manual](https://download.gigabyte.com/FileList/Manual/mb_manual_b860i-aorus-pro-ice_1003_e.pdf)):

1. With the system in S5 (soft-off), PSU still powered, rename the
   extracted BIOS file to `gigabyte.bin` on a FAT32 USB stick.
2. Insert that stick in the **Q-Flash Plus** port (not an arbitrary
   port).
3. Press the Q-Flash Plus button. QFLED blinks while matching/flashing
   and stops when the main flash completes.
4. Power on, enter Setup, **Load Optimized Defaults**, then apply the
   checklist.

Pitfalls: wrong model file, wrong USB port for Plus, interrupting
power, skipping Load Optimized Defaults, and assuming F10a/F10b are
newer than F10.

## Target settings (checklist)

Tags: **R** = required for current virt features; **S** = recommended
for Arrow Lake stability on this overcommitted Mini-ITX; **O** =
optional / leave default unless debugging.

Paths are Advanced Mode unless noted. Gigabyte Intel 800 guide:
[mb_manual_intel800-bios_e_v2.pdf](https://download.gigabyte.com/FileList/Manual/mb_manual_intel800-bios_e_v2.pdf).

### Virtualization and PCIe

| Setting | Value | Tag | Why |
|---------|-------|-----|-----|
| Tweaker → Advanced CPU Settings → Intel(R) Virtualization Technology (VT-x) | Enabled | R | KVM needs hardware virt. Exact label may sit under Advanced CPU Settings; enable if present. |
| Settings → Miscellaneous → VT-d | Enabled | R | Intel VT-d for IOMMU / VFIO / SR-IOV DMA remapping. F7+ defaults this on; confirm after Load Optimized Defaults. ([Gigabyte 800 BIOS](https://download.gigabyte.com/FileList/Manual/mb_manual_intel800-bios_e_v2.pdf); [Proxmox PCI Passthrough](https://pve.proxmox.com/wiki/PCI_Passthrough)) |
| SR-IOV Support (look under Settings / IO Ports / PCI Subsystem if present) | Enabled | R | Required for X710 VF creation. **Uncertainty:** the Intel 800 consumer BIOS guide does not document this item; some Gigabyte boards omit it and still enumerate VFs when VT-d is on. If missing, rely on VT-d + existing `enp2s0f1np1` VF setup. ([Intel X710 SR-IOV guide](https://cdrdv2-public.intel.com/331346/xl710-sr-iov-config-guide-gbe-linux-brief.pdf)) |
| Settings → IO Ports → Above 4G MMIO BIOS assignment | Enabled | R/S | 64-bit MMIO for large BARs (iGPU + X710). ([Gigabyte 800 BIOS](https://download.gigabyte.com/FileList/Manual/mb_manual_intel800-bios_e_v2.pdf)) |
| Settings → IO Ports → Re-Size BAR Support | Disabled | S | Proxmox documents Re-Size BAR / SAM as unsupported in VMs and a Code-43 footgun for some GPUs; recommended off for passthrough hosts. ([Proxmox PCI Passthrough](https://pve.proxmox.com/wiki/PCI_Passthrough)) |
| ACS / IOMMU grouping toggles | leave defaults if present | O | Consumer B860 ACS is incomplete; this fleet already uses `allow_unsafe_interrupts=1`. Do not chase ACS override in BIOS folklore. ([igpu_passthrough README](../../ansible/roles/igpu_passthrough/README.md)) |

### Boot / firmware class

| Setting | Value | Tag | Why |
|---------|-------|-----|-----|
| CSM Support (Boot menu, if still present) | Disabled | R | Host is UEFI Proxmox; iGPU guest is OVMF. CSM re-inits VGA in legacy mode and breaks passthrough re-init. ([Proxmox PCI Passthrough](https://pve.proxmox.com/wiki/PCI_Passthrough)) |
| Secure Boot | Disabled (unless you have enrolled PVE keys) | S | F8 makes Secure Boot the **system default**. Stock Proxmox VE boot is typically unsigned relative to OEM keys — confirm the host still boots after defaults. Re-enable only with a deliberate Secure Boot plan. |
| Fast Boot | Disabled | S | Full device init every POST; safer after flash and for passthrough hardware. |

### iGPU (full passthrough to VM 109)

| Setting | Value | Tag | Why |
|---------|-------|-----|-----|
| Settings → IO Ports → Internal Graphics | Enabled | R | Device `00:02.0` must exist for vfio-pci to bind. Host drivers stay blacklisted; "enabled in BIOS" ≠ "owned by host". ([igpu_passthrough README](../../ansible/roles/igpu_passthrough/README.md)) |
| Settings → IO Ports → Initial Display Output | IGFX | S | Prefer onboard graphics for POST so the discrete path (X710 only in x16) is not assumed as primary. |
| Multi-Monitor / PEG as primary | do not force PEG-only | S | No host dGPU; forcing PCIe slot primary can hide the iGPU during POST. |

### Power (Arrow Lake heat-soak / Vdroop path)

Core Ultra 5 225 is a **65 W** Processor Base Power / **121 W** Maximum
Turbo Power SKU
([Intel ARK](https://www.intel.com/content/www/us/en/products/sku/241070/intel-core-ultra-5-processor-225-20m-cache-up-to-4-90-ghz/specifications.html)).
Prior crashes followed package soaks ~90–94 °C then load-release SoC
CrashLog — keep power delivery inside Intel defaults, not Gigabyte
uncapped profiles.

| Setting | Value | Tag | Why |
|---------|-------|-----|-----|
| Tweaker → Enhanced Multi-Core Performance | Disabled / Auto (not force-all-cores-max) | S | Gigabyte's MCE analogue: applies highest Turbo ratio to all cores. Raises sustained package power and VRM heat on Mini-ITX. ([Gigabyte 800 BIOS](https://download.gigabyte.com/FileList/Manual/mb_manual_intel800-bios_e_v2.pdf)) |
| Tweaker → CPU Upgrade / GIGABYTE PerfDrive | Default / stock (not Performance Extreme) | S | Avoid marketing performance presets. |
| Tweaker → Advanced CPU Settings → Turbo Power Limits | Intel Default / **Baseline** if offered; else Auto with PL1/PL2 matching ARK | S | Prefer Intel Baseline/Default over board "Performance" or uncapped limits. For this non-K 65 W part, Auto tied to Intel limits is the stability target; do not raise PL1/PL2 by hand. ([Intel Default profiles discussion](https://skatterbencher.com/2025/03/16/skatterbencher-84-core-ultra-9-285k-overclocked-to-5800-mhz/); crash mitigations in [proxmox-hardware-crash.md](proxmox-hardware-crash.md)) |
| C-States Control | Enabled (Auto child options) | S | Keep C-states on for idle thermals. Deep C-state + Vdroop lockups are a known Arrow Lake class of issue under heat soak — if CrashLog returns after F10 + Baseline, try limiting Package C-State to C6/C8 as an **experiment** (label as such; not primary evidence). |
| Intel(R) Speed Shift Technology | Enabled | O | Hardware P-states; leave on unless debugging. |
| CPU EIST Function | Enabled / Auto | O | Leave on. |
| Settings → Platform Power → Platform Power Management (ASPM) | Disabled for stability first; re-enable only if idle power matters and PCIe is clean | S | ASPM has a long history of PCIe ASPM-related AER / surprise-down on consumer NICs. X710 SR-IOV prefers boring link power. **Community-leaning:** prefer Disabled on 24/7 passthrough hosts until proven safe. |
| PEG ASPM / PCH ASPM / DMI ASPM | Disabled if parent ASPM off | S | Follow Platform Power Management. |

### Memory (~95% commit, prior IMC stress)

| Setting | Value | Tag | Why |
|---------|-------|-----|-----|
| Tweaker → Extreme Memory Profile (X.M.P.) | Disabled (JEDEC / Auto SPD) | S | Prefer JEDEC. Crash mitigations already allow dropping 5600 → 5200 MT/s if IMC errors continue. ([proxmox-hardware-crash.md](proxmox-hardware-crash.md)) |
| DDR5 XMP Booster / A.I. XMP Booster | Disabled | S | Marketing memory boosters; avoid on a saturated IMC. |
| System Memory Multiplier | Auto (or explicit JEDEC 5200 if still unstable) | S | Do not chase high MT/s under ZFS ARC + guest commit. |
| Gear Mode | Auto (Gear 2 if offered and Auto fails training) | S | Leave Auto unless training fails; Gear 2 is the usual Arrow Lake desktop default at JEDEC rates (**community consensus**, confirm on this board). |
| Memory Boot Mode | Normal | S | Avoid Aggressive/Fast Boot memory shortcuts after a flash. |
| Memory / IMC voltage overrides | leave Auto | S | Only nudge SoC/IMC VDD if EDAC/`HardwareMemoryControllerErrors` persists after JEDEC — not as a first step. |

### Thermal / fans / VRM

| Setting | Value | Tag | Why |
|---------|-------|-----|-----|
| Smart Fan / CPU_FAN / SYS_FAN curves | Quiet→Performance mid; keep VRM airflow | S | Mini-ITX exhaust was an explicit mitigation. Watch `ProxmoxBoardSensorHot` / `gigabyte_wmi`. |
| CPU Over Temperature Protection / CPU Thermal Monitor | Enabled | S | Keep hardware thermal protection on. |

### Wake / power-loss (unattended hypervisor)

| Setting | Value | Tag | Why |
|---------|-------|-----|-----|
| Settings → Platform Power → AC BACK | Memory (restore last state) or Always On | S | Server-like: return to running after power loss. Prefer **Memory** if you want soft-off to stay off. ([Gigabyte 800 BIOS](https://download.gigabyte.com/FileList/Manual/mb_manual_intel800-bios_e_v2.pdf)) |
| ErP | Disabled | S | ErP cuts S5 USB/wake power; conflicts with some wake paths and Q-Flash Plus expectations. |
| Wake on LAN / RTC wake | leave as needed | O | Optional. |

Save a BIOS profile under Save & Exit → Save Profiles after the
checklist looks right.

## Avoid

Do **not** enable on this 24/7 Proxmox box:

- **F10b / D5 Single Boost / gaming PerfDrive presets** — gaming latency
  features, not hypervisor stability.
- **Enhanced Multi-Core Performance**, uncapped Turbo Power Limits,
  manual PL1/PL2 above Intel ARK (65 W / 121 W for the 225).
- **XMP / EXPO / XMP Booster** while commit stays ~95% and IMC errors
  are in the crash history.
- **Re-Size BAR** for the passthrough host (Proxmox recommendation).
- **CSM / Legacy** boot with an OVMF iGPU guest.
- **Secure Boot** left at F8+ factory default without verifying PVE
  still boots.
- **ASPM Aggressive** / untested deep PCIe power saving on the X710
  path.
- **Disabling Internal Graphics** while VM 109 expects `00:02.0`.
- **BIOS Flash Protection** while you still need recovery flashes.
- Forum ACS override / hidden "IOMMU bypass" toggles — not validated
  for this board; kernel already carries `allow_unsafe_interrupts=1`.

## After reboot — verify

Run on `proxmox` after the first clean POST into the OS:

```bash
# BIOS tip and date
sudo dmidecode -s bios-version
sudo dmidecode -s bios-release-date
# expect: F10

# Microcode (compare to pre-flash 0x11a on F6)
grep -E 'microcode|model name' /proc/cpuinfo | head
# or Prometheus: node_cpu_microcode_info

# IOMMU / DMAR
dmesg | grep -e DMAR -e IOMMU -e 'remapping'
# expect DMAR: IOMMU enabled / IRQ remapping

# iGPU vfio bind (VM 109)
lspci -k -s 00:02.0
# Kernel driver in use: vfio-pci

# X710 SR-IOV VFs (adjust PF if needed)
lspci | grep -c 'Virtual Function'
ip -br link | grep -E 'enp2s0f1|vf'
# alert SRIOVVirtualFunctionsMissing watches the telemetry count

# BERT should be clear on a clean boot after flash
journalctl -k -b | grep -i BERT || true
# node_hardware_bert_error_records should be 0 after a clean reboot
```

Prometheus / alerts:

- `node_dmi_info{host="proxmox",bios_version="F6"}` becomes absent and
  `bios_version="F10"` appears → **`ProxmoxBIOSOutdated` clears
  automatically**. The expr is `node_dmi_info{host="proxmox",bios_version!="F10"} == 1`,
  so any other version (F6, F8, a future beta) fires it. Check the loaded rule
  in Prometheus, not just the absence of an alert: the host reports F10, which
  silences both this expr and the old F6-only one.
- Confirm `node_hardware_pci_driver_bound{device_name="igpu"} == 1`,
  SR-IOV gauges, and no new `ProxmoxHardwareErrorBERT`.
- Dashboard: `fleet-hardware`.

Guest smoke: start TrueNAS (order 1), wait for `truenas-storage`
**active**, then remaining VMs; confirm VM 109 QSV/iGPU and X710 VFs
inside guests.

## Doc / alert follow-ups

| Item | Status |
|------|--------|
| `ProxmoxBIOSOutdated` | Expr is `bios_version!="F10"`; annotation names the F10 floor. Cleared on the 2026-11-07 flash. |
| [proxmox-host.md](../services/proxmox-host.md) Board/BIOS | Live AMI `F10`, 2026-06-11, microcode `0x121`. |
| Next crash note | Compare against F6 baseline microcode `0x11a` → post-flash `0x121`. |

## Sources

Primary:

- [Gigabyte B860I AORUS PRO ICE support (BIOS)](https://www.gigabyte.com/us/Motherboard/B860I-AORUS-PRO-ICE/support)
- [AORUS B860I AORUS PRO ICE BIOS list](https://www.aorus.com/motherboards/b860i-aorus-pro-ice/support/bios)
- [B860I AORUS PRO ICE user manual (Q-Flash Plus port)](https://download.gigabyte.com/FileList/Manual/mb_manual_b860i-aorus-pro-ice_1003_e.pdf)
- [Gigabyte Intel 800 Series BIOS Setup Guide](https://download.gigabyte.com/FileList/Manual/mb_manual_intel800-bios_e_v2.pdf)
- [Gigabyte product page — Q-Flash Plus steps](https://www.gigabyte.com/Motherboard/B860I-AORUS-PRO-ICE)
- [Intel Core Ultra 5 225 ARK (65 W / 121 W)](https://www.intel.com/content/www/us/en/products/sku/241070/intel-core-ultra-5-processor-225-20m-cache-up-to-4-90-ghz/specifications.html)
- [Proxmox VE — PCI Passthrough (BIOS options)](https://pve.proxmox.com/wiki/PCI_Passthrough)
- [Intel Ethernet X710/XL710 SR-IOV config guide (VT-d platform req.)](https://cdrdv2-public.intel.com/331346/xl710-sr-iov-config-guide-gbe-linux-brief.pdf)

Secondary / interpretive (not sole authority):

- [SkatterBencher #84 — Intel Arrow Lake Baseline / Performance / Extreme profiles](https://skatterbencher.com/2025/03/16/skatterbencher-84-core-ultra-9-285k-overclocked-to-5800-mhz/)
- Fleet crash notes: [proxmox-hardware-crash.md](proxmox-hardware-crash.md)
