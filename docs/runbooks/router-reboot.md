# Reboot the LAN router (192.168.3.1)

> - Only on request. The internet and the tailnet (your SSH too) drop for 2–5
>   minutes.
> - Refused 01:30–05:30. Don't use `ROUTER_ARGS=--force` unless asked.
> - Three failed logins lock the account. The script tries once. On
>   `login rejected`, stop and tell the operator.
> - Never print the password (`secrets/router/secrets.yaml`, user `admin`).

Try first, in order: `systemctl restart tailscaled` on the relayed node; check
the router's UDP forwards for the pinned Tailscale ports and the DHCP
reservations.

1. `make router-status`: login only, prints `direct`/`RELAY` per peer.
2. `make reboot-router` (dry run: `ROUTER_ARGS=--dry-run`). It runs on
   the `proxmox` container, waits for the router, then `tailscale ping`s every peer.
   Exit 1 means some peers are still relayed: restart `tailscaled` there.
3. Log: `/root/router-reboot/last-run.log` in the `proxmox` container.

| Error | Fix |
|---|---|
| cert does not match pinned fingerprint | Check by hand, update `CERT_SHA256` in `scripts/router-reboot.py` |
| `sops could not read` | the container's SSH host key changed: update `.sops.yaml`, `sops updatekeys` |
| did not return within 420s | Power-cycle the router |
