# NFS slow or stuck (`Nfs*` alerts)

> - Never `find`/`du` a huge tree of small files over NFS from a guest. It
>   wedged the share on 2026-09-18.
> - iperf speed says nothing about NFS: WRITE/COMMIT latency is TrueNAS
>   metadata and fsync work.

Look: Grafana `fleet-nfs`; on the client `nfsstat -c` and
`mountstats /mnt/nfs/<share>`.

| Alert | Cause | Fix |
|---|---|---|
| `NfsMetadataBound`, `NfsShareLookupSlow` | Many tiny files | Put the app on an ext4 image loop-mounted from the share (as GitLab does) |
| `NfsShareWriteSlow` | Busy share | Check `rsize/wsize=1M`, `nconnect=8` on the mount |
| `NfsShareCommitSlow` | Something fsyncs on NFS | Move databases off NFS |
| `NfsClientRetransmits`, `NfsShareMajorTimeouts` | TrueNAS or the path | Check `fleet-truenas` (`TrueNASHighIOWait`, `TrueNASDiskSaturated`) |
| `NfsVmRootOffLan` | PVE mounts `truenas-storage` via the wrong address | Stop VMs 109–112, set `server 192.168.3.9` in `storage.cfg`, remount `/mnt/pve/truenas-storage` |
| `NfsVmRootMountMissing` | VM-root export not mounted | `pvesm status`; guests are stuck until it is active |
