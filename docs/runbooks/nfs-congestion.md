# NFS slow or stuck (`Nfs*` alerts)

> - Never `find`/`du` a huge tree of small files over NFS from a guest. It
>   wedged the share on 2026-09-18.
> - iperf speed says nothing about NFS: WRITE/COMMIT latency is the server's
>   ZFS metadata and fsync work.

The only NFS left: VM 110 mounts `/mnt/ssd/gitlab` and
`/mnt/ssd/container-registry` from the Proxmox host (`roles/zfs`).

Look: Grafana `fleet-nfs`; on the client `nfsstat -c` and
`mountstats /mnt/nfs-gitlab`; on the host `nfsstat -s`, `zpool iostat -v ssd 5`.

| Alert | Cause | Fix |
|---|---|---|
| `NfsMetadataBound`, `NfsShareLookupSlow` | Many tiny files | Put the app on an ext4 image loop-mounted from the share (as GitLab does) |
| `NfsShareWriteSlow` | Busy share | Check `rsize/wsize=1M`, `nconnect=8` on the mount |
| `NfsShareCommitSlow` | Something fsyncs on NFS | Move databases off NFS |
| `NfsClientRetransmits`, `NfsShareMajorTimeouts` | The host's nfsd or the VF path | `systemctl status nfs-server`, `exportfs -v` on the host; `ZfsPool*` alerts |
