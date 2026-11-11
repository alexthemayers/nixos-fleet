# Runbook: NFS congestion and metadata-bound shares

Use this when `NfsVmRootOffLan`, `NfsVmRootMountMissing`,
`NfsMetadataBound`, `NfsShareWriteSlow`,
`NfsShareCommitSlow`, `NfsShareLookupSlow`, `NfsClientRetransmits`, or
`NfsShareMajorTimeouts` fires, or when a service on NFS is orders of
magnitude slower than iperf to the same host.

**Do not `find` / `du` a hex fanout or millions of small files on raw
NFS from the VM.** That wedged the share on 2026-09-18.

iperf on this mesh is ~6–10 Gbit/s. That does not bound NFS: a WRITE
can sit at 180 ms and a COMMIT at 1 s because the NAS is doing POSIX
metadata or a server-side fsync.

## Confirm

Dashboard: Grafana folder `fleet`, `fleet-nfs`.

```bash
# per host (already scraped)
curl -sS -G http://proxmox-observability-debian:9090/api/v1/query \
  --data-urlencode \
  'query=sum by (host,method) (rate(node_nfs_requests_total{proto="4"}[10m])) > 1'

# per export (after collector.mountstats is deployed)
curl -sS -G http://proxmox-observability-debian:9090/api/v1/query \
  --data-urlencode \
  'query=node_mountstats_nfs_mountpoint_info'
```

On the VM:

```bash
nfsstat -c
mountstats /mnt/nfs/<share>
```

## What to do

1. **LOOKUP/GETATTR storm, tiny files** (`NfsMetadataBound`,
   `NfsShareLookupSlow`): put a sparse ext4 image on the share and
   loop-mount it (the GitLab and registry-cache roles in
   `fleet.debian_guest`, see [custom-options.md](../custom-options.md)). Do
   not keep the application on raw NFS.

2. **Slow WRITE while busy** (`NfsShareWriteSlow`): larger I/O
   (`rsize`/`wsize` 1 MiB, `nconnect=8`, already in
   `config/nfs-mount.nix`), or the same loopback pattern.

3. **Slow COMMIT** (`NfsShareCommitSlow`): the share is fsyncing to
   TrueNAS. Databases and `metadata_fsync` do not belong here. NFS COMMIT
   comes from the shares in the next section, or guest-root raw files
   on the LAN mount
   ([vm-roots-lan-nfs](../adr/2026-11-11-vm-roots-lan-nfs.md)).

4. **Retransmits / major timeouts**: TrueNAS nfsd, ZFS, or the path to
   the export. Check `TrueNASHighIOWait` / `TrueNASDiskSaturated` on
   `fleet-truenas`.

5. **`NfsVmRootOffLan`**: `storage.cfg` on `proxmox` is mounting
   `truenas-storage` from somewhere other than `192.168.3.9`. Stop guests
   109 to 112, set `server 192.168.3.9`, and remount
   `/mnt/pve/truenas-storage`. Confirm `addr=192.168.3.9` and
   `clientaddr=192.168.3.100`.

6. **`NfsVmRootMountMissing`**: the export is not mounted at all.
   `pvesm status` should show `truenas-storage` active. If guests are
   still running, their roots are stuck on the old mount.

## Shares in this fleet

Every `fileSystems` NFS client of `truenas-scale` is in scope: GitLab
state image, container-registry, Jellyfin, Immich, Paperless, Luanti,
OpenArena, Actual Budget, and the hypervisor `truenas-storage` pool.
Alerts label `host` and, for mountstats, `export`.
