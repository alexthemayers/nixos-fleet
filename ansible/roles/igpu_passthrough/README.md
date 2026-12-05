# iGPU passthrough (Arrow Lake-S, `8086:7d67`, `00:02.0`)

The whole iGPU goes to VM 109 (`hostpci1`); the host gets no GPU. This
role only verifies that `vfio-pci` holds the device. The `kernel` role does
the work:

- GRUB (`grub_cmdline` in `group_vars/all/vars.yml`): `intel_iommu=on
  iommu=pt module_blacklist=xe` plus unused `i915.*` options.
- `/etc/modprobe.d/vfio-gpu.conf`: blacklist `i915` and `xe`,
  `options vfio-pci ids=8086:7d67`, and
  `vfio_iommu_type1 allow_unsafe_interrupts=1` (the board lacks ACS).

Changes need a host reboot. Check with `lspci -nnk -s 00:02.0` (driver
`vfio-pci`) and the metric `node_hardware_pci_driver_bound{device_name="igpu"}`.

In the NixOS move this flips: remove the vfio binding and the `xe` blacklist
so the host drives the iGPU for Jellyfin and Immich.
