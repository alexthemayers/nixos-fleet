# Retire TrueNAS: cutover and rollback (one-off)

TrueNAS (VM 100) hands the `hdd` and `ssd` pools to the Proxmox host
(`ansible/roles/zfs`). Delete this file once VM 100 is destroyed.

> - Never let VM 100 and the host import a pool at the same time: it corrupts
>   the pool. VM 100 loses its disks and autostart before the host imports.
> - No `zpool upgrade` on the host while rollback is possible: ZFS 2.4 features
>   make the pools unreadable to TrueNAS (2.3.9).
> - Both pools are encrypted. The keys come out of TrueNAS once; the live copy
>   is `/etc/zfs/keys/<pool>.key` (0400), the backup `secrets/proxmox-host`.
> - Stop at the first unexpected result and decide: fix forward or roll back.

`H$` is `root@proxmox`, `L$` the laptop at the repo root on `main` (the
branch is merged first), after the usual rsync to `/root/nixos-fleet-deploy`
(docs/deployments.md). Not between 01:30 and 05:30 (backups, sanoid).

## Cutover (30–60 min outage)

1. No outage yet. Record what TrueNAS set, for the checks and the rollback:
   ```
   H$ tn() { qm guest exec 100 --timeout 60 -- "$@" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("out-data", ""))'; }
   H$ { tn zfs get -r -H -o name,property,value,source mountpoint,canmount,keylocation,encryptionroot,acltype hdd ssd; tn zpool get -H cachefile hdd ssd; } > /root/truenas-zfs-props.txt
   ```
   Check in that file, and plan step 3 from it:
   - every `encryptionroot` is `hdd` or `ssd` (another one needs its own key);
   - `mountpoint` with source `local` below the pool roots (e.g. `ssd/ix-apps`
     at `/.ix-apps`): each gets `canmount=off` in step 3, unless it's data;
   - `acltype` of `hdd/media` and `hdd/photos`: any `nfsv4` gets `posix` in step 3;
   - `ssd/proxmox/storage-pool` is a dataset (`ssd-images` needs a mountpoint).
   - TrueNAS's periodic snapshots are named `<dataset>@auto-*`:
     `tn zfs list -H -t snapshot -o name | grep -c @auto-` is their count.

   Then the keys and TrueNAS config out, and the sops backup:
   ```
   H$ install -d -m 700 /etc/zfs/keys
   H$ for p in hdd ssd; do qm guest exec 100 --timeout 60 -- midclt call -j pool.dataset.export_key $p | python3 -c 'import json,os,re,sys; k=json.load(sys.stdin)["out-data"].strip().strip(chr(34)); assert re.fullmatch("[0-9a-fA-F]{64}", k); os.umask(0o277); open(sys.argv[1], "w").write(k)' /etc/zfs/keys/$p.key; done
   H$ qm guest exec 100 -- sh -c 'umask 077; tar -C /data -cf /mnt/ssd/truenas-config-$(date +%F).tar freenas-v1.db pwenc_secret'
   L$ mkdir -p secrets/proxmox-host && ssh root@proxmox 'for p in hdd ssd; do printf "%s_key: %s\n" $p "$(cat /etc/zfs/keys/$p.key)"; done' | sops encrypt --filename-override secrets/proxmox-host/secrets.yaml --input-type yaml --output-type yaml /dev/stdin > secrets/proxmox-host/secrets.yaml
   ```
   Check: `ls -l /etc/zfs/keys` shows two 64-byte 0400 files;
   `sops decrypt secrets/proxmox-host/secrets.yaml` lists both (don't paste it).
   Commit `secrets/proxmox-host/secrets.yaml`.
2. Outage starts. Silence `ZfsPool*`, `ServiceDown` and `EndpointDown` for two
   hours. Stop the consumers, unmount TrueNAS's NFS while it still answers,
   snapshot everything, stop TrueNAS:
   ```
   H$ systemctl stop systemd-nspawn@proxmox; qm shutdown 110 --timeout 180
   H$ pvesm set truenas-storage --disable 1; systemctl disable --now wait-truenas
   H$ umount /mnt/nfs/media /mnt/nfs/immich/photos /mnt/nfs/immich/model-cache /mnt/nfs/backup-relay /mnt/nfs/proxmox-state /mnt/pve/truenas-storage
   H$ for p in hdd ssd; do qm guest exec 100 -- zfs snapshot -r $p@pre-host-import; done
   H$ qm shutdown 100 --timeout 300 && qm set 100 --onboot 0 --delete scsi1,scsi2,scsi3,scsi4
   ```
   Check: `findmnt -t nfs4` is empty.
3. Import by stable disk names (`-N`: nothing mounts yet), test each key, apply
   what step 1 found, then mount:
   ```
   H$ zpool import -d /dev/disk/by-id -f -N hdd && zpool import -d /dev/disk/by-id -f -N ssd
   H$ for p in hdd ssd; do zfs load-key -L file:///etc/zfs/keys/$p.key $p; done
   H$ zfs set acltype=posix hdd/photos          # and hdd/media if it was nfsv4
   H$ zfs set canmount=off ssd/ix-apps          # and any other stray local mountpoint
   H$ zfs set mountpoint=/mnt/hdd hdd && zfs set mountpoint=/mnt/ssd ssd
   H$ zfs mount -a && zfs list -o name,mounted,mountpoint
   ```
   Check: every data dataset is mounted under `/mnt`; nothing outside it;
   `/mnt/ssd/proxmox/storage-pool/images/110/` holds VM 110's disk.
4. Host config. `L$ make proxmox-host-check` first: besides this change,
   expect only the old locale and old-kernel drift. Then
   `L$ make deploy-proxmox-host` (`zfs` role: keylocation, cachefile, key unit,
   sanoid, NFS exports; plus fstab, `storage.cfg`, container binds, firewall,
   ARC). Then:
   ```
   H$ exportfs -ra && exportfs -v
   H$ systemctl is-enabled zfs-load-keys sanoid.timer
   H$ echo 25769803776 > /sys/module/zfs/parameters/zfs_arc_max
   H$ pvesm status | grep ssd-images     # active
   ```
   Remove the leftovers: `wait-truenas.{service,sh}` (`/etc/systemd/system`,
   `/usr/local/sbin`), `truenas-zpool-metrics.{service,timer,py}`,
   `/var/lib/prometheus/node-exporter/truenas-zpool.prom`; `systemctl daemon-reload`.
5. Container: `H$ make deploy-container` (adds group `media`). Then owners, in
   the container (`machinectl shell proxmox`):
   ```
   find /mnt/nfs/media -path /mnt/nfs/media/arr-stack/tdarr -prune -o -print0 | xargs -0 chgrp -h media
   find /mnt/nfs/media -path /mnt/nfs/media/arr-stack/tdarr -prune -o -print0 | xargs -0 setfacl -b
   find /mnt/nfs/media -path /mnt/nfs/media/arr-stack/tdarr -prune -o -print0 | xargs -0 chmod g+rwX,o+rX
   find /mnt/nfs/media -path /mnt/nfs/media/arr-stack/tdarr -prune -o -type d -print0 | xargs -0 chmod g+s
   chown -R immich:immich /mnt/nfs/immich/photos /mnt/nfs/immich/model-cache
   chown -R backup-relay:backup-relay /mnt/nfs/backup-relay
   systemctl restart sonarr radarr bazarr qbittorrent jellyfin immich-server immich-machine-learning
   ```
6. VM 110: `H$ sed -i 's/^\(scsi0\|ide2\): truenas-storage:/\1: ssd-images:/' /etc/pve/qemu-server/110.conf && qm start 110`
   (`ide2` is the cloud-init drive),
   then `L$ make deploy-debian-gitlab ANSIBLE_ARGS="--tags gitlab"` (NFS from the host;
   the host's firewall allows only 192.168.3.26, so check VM 110 still has it).
   It booted with the old `truenas-scale` mounts, so on VM 110 afterwards:
   `findmnt /var/gitlab/state` and `gitlab-ctl restart`.
7. Edge: `L$ make deploy-host HOST=xcloud-caddy` (drops the TrueNAS vhost).
8. Reboot once to prove boot unlock and import: `L$ CONFIRM=yes make updates-proxmox CMD=shutdown-guests`,
   `CMD=reboot`, `CMD=start-guests`, `CMD=verify`.
9. Verify, then remove the silence:
   - `zpool status` clean; Prometheus `node_zfs_zpool_state{state="online"}`
     has hdd and ssd at 1; no `ZfsPool*`, `ServiceDown` or `EndpointDown`.
   - Writes: `machinectl shell proxmox` then
     `runuser -u sonarr -g sonarr -G media -- touch /mnt/nfs/media/series/.t && rm /mnt/nfs/media/series/.t`;
     upload a photo in Immich; play something in Jellyfin.
   - GitLab: sign in, push to a test branch, `docker login registry...`.
   - Next morning: postgres (02:00) and GitLab (03:00) backups in
     `/mnt/ssd/backup-relay`, `state-backup` at 03:00, sanoid's
     `autosnap_*_daily` snapshots of every dataset after 05:00
     (`zfs list -t snapshot -o name | grep -c autosnap`).

## Rollback (until VM 100 is destroyed, ~20 min)

Data written meanwhile stays: both sides use the same pools.

1. `H$ systemctl stop systemd-nspawn@proxmox nfs-server; qm shutdown 110 --timeout 180`
2. Hand the pools back as TrueNAS had them: the values in
   `/root/truenas-zfs-props.txt` (step 1). Usually:
   ```
   H$ systemctl disable zfs-load-keys sanoid.timer
   H$ zfs set keylocation=prompt hdd ssd && zfs inherit mountpoint hdd ssd
   H$ zfs inherit canmount ssd/ix-apps          # each canmount set in step 3
   H$ zpool set cachefile=none hdd && zpool set cachefile=none ssd
   H$ zpool export hdd && zpool export ssd
   ```
3. Give VM 100 its disks back and start it:
   ```
   H$ qm set 100 --onboot 1 \
        --scsi1 /dev/disk/by-id/ata-ST26000NM000C-3WE103_ZXA074LK \
        --scsi2 /dev/disk/by-id/ata-ST26000NM000C-3WE103_ZXA0MZY4 \
        --scsi3 /dev/disk/by-id/ata-WD_Blue_SA510_2.5_1000GB_25102G800999 \
        --scsi4 /dev/disk/by-id/ata-WD_Blue_SA510_2.5_1000GB_25102G802798
   H$ qm start 100
   ```
   If TrueNAS doesn't import them at boot (last imported by another host):
   Storage → Import Pool in the UI, or `zpool import -f -R /mnt hdd` inside
   VM 100. TrueNAS unlocks them from its own key store.
4. `L$ git revert` the retirement commit; `L$ make deploy-proxmox-host`
   (NFS mounts, `wait-truenas`, `truenas-storage`, `/mnt/nfs` bind, firewall);
   `H$ systemctl disable --now nfs-server`; set VM 110's `scsi0` and `ide2` back to
   `truenas-storage:`; `L$ make deploy-container`, `deploy-host HOST=xcloud-caddy`,
   `deploy-debian-gitlab ANSIBLE_ARGS="--tags gitlab"`; start VM 110.
5. Not undone, and harmless under TrueNAS (its NFS maps everyone to root):
   owners, setgid, `acltype=posix`, sanoid snapshots. A bad owner or ACL
   change: `zfs rollback` that dataset to `@pre-host-import` (loses writes
   since then).

After VM 100 is destroyed there is no quick rollback: reinstall TrueNAS from
its ISO and import the pools with the keys from `secrets/proxmox-host`.

## Afterwards (each its own go)

TrueNAS's `auto-*` snapshots get the same 7 days as sanoid's, which only
prunes its own. List those older than 7 days, then destroy them; once a week
has passed since the cutover, none remain:
```
H$ old_auto() { zfs list -H -p -t snapshot -o name,creation | awk -v cut=$(( $(date +%s) - 7*86400 )) '$1 ~ /@auto-/ && $2 < cut {print $1}'; }
H$ old_auto | wc -l
H$ old_auto | xargs -r -n1 zfs destroy
```
Destroy VM 100; delete `hdd/timemachine`, `hdd/.system`, `ssd/ix-apps`, the
`@pre-host-import` snapshots, `/mnt/ssd/truenas-config-*.tar` and
`/root/truenas-zfs-props.txt`; delete this runbook. `hdd/documents` stays,
served by nothing.
