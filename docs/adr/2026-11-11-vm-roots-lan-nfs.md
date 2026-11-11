---
status: accepted
date: 2026-11-11
---

# VM root files are raw on LAN NFS

## Context and Problem Statement

Guest roots for VMs 109 to 112 sit on
`truenas-scale:/mnt/ssd/proxmox/storage-pool`. The hypervisor resolved that
name through MagicDNS and mounted it on `tailscale0` (MTU 1280). Every
root write was a qcow2 cluster over WireGuard, then a 128K ZFS record on
the SA510 mirror. Guest write latency sat at 53–204 ms while the disks
themselves serviced writes in 2–3 ms. Should the disk path stay on that
mount, and in what shape?

## Decision Drivers

* Restarting `tailscaled` on `proxmox` stalls every guest root
* The export is already open to the hypervisor's LAN address
  `192.168.3.100`, and TrueNAS answers on `192.168.3.9`
* Roots stay on this dataset until a local NVMe exists
  ([nfs-vm-roots](2026-09-07-nfs-vm-roots.md))
* The update windows need a rollback point. Proxmox cannot snapshot a raw
  file on NFS

## Considered Options

* Leave the MagicDNS mount and the qcow2 files
* Move the disks to iSCSI on the SA510 pool
* Mount the export at `192.168.3.9`, store raw files, set `recordsize=16K`

## Decision Outcome

Chosen option: "Mount the export at `192.168.3.9`, store raw files, set
`recordsize=16K`", because that drops WireGuard and the qcow2 cluster size
from the disk path without a new protocol or a new drive.

`ansible/roles/pve_config/templates/storage.cfg.j2` sets
`server 192.168.3.9` and `format raw`. New guests import with `format=raw`.
The dataset property is set on TrueNAS (`zfs set recordsize=16K
ssd/proxmox/storage-pool`) and applies only to data written after the
change. An update window snapshots that dataset instead of `qm snapshot`.

### Consequences

* Good, because a `tailscaled` restart on the hypervisor no longer freezes
  guest roots
* Good, because small guest writes no longer round up to a 64K qcow2
  cluster and a 128K ZFS record
* Bad, because a TrueNAS hang still freezes every guest root
* Bad, because rollback is a ZFS clone and a file copy, not
  `qm rollback`. The dataset snapshot is crash-consistent: it does not
  freeze the guest filesystems the way `qm snapshot` did

## Validation

Applied on 2026-11-11, in this order, from `proxmox`:

1. Set `server 192.168.3.9` in `/etc/pve/storage.cfg`, unmount
   `/mnt/pve/truenas-storage`, then `pvesm status`. `findmnt` showed
   `addr=192.168.3.9` and `clientaddr=192.168.3.100`.
2. `qm guest exec 100 -- /usr/sbin/zfs set recordsize=16K
   ssd/proxmox/storage-pool`, then `zfs get` read `16K`. This was before
   any raw file was written, so the new files are 16K records.
3. `qm delsnapshot` removed every snapshot on VMs 109 to 112.
   `/etc/pve/qemu-server/109.conf` through `112.conf` have no
   `[snapshot]` sections after that.
4. `qm disk move <vmid> scsi0 truenas-storage --format raw --delete 1`
   for 110, then 111, 109, and 112. `qm config` shows `scsi0` on
   `vm-<vmid>-disk-0.raw`.
5. `qm start` 109 to 112. Settled 4KiB `O_SYNC` samples were about 6 ms
   on VM 112 and about 35 ms on VM 110.

`NfsVmRootOffLan` is quiet while `mountaddr` is `192.168.3.9`.
`scripts/test_updates_scripts.py` covers the dataset snapshot the update
windows take. A read-only `qm guest exec 100 -- /usr/sbin/zfs list -H -t
snapshot -o name -r ssd/proxmox/storage-pool` returns `exitcode` 0.

## More Information

[proxmox-host.md](../services/proxmox-host.md),
[updates.md](../runbooks/updates.md).
iSCSI was the other way to drop qcow2. The Garage zvol and target are
gone ([decommission-garage](2026-11-06-decommission-garage.md)), and a
new LUN would still commit to the same SA510 ZIL.
