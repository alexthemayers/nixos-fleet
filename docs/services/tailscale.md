# Tailscale

Every host joins the tailnet; services are reached by MagicDNS name. Module:
`services/tailscale.nix` (NixOS), `tailscale` roles (Ansible).

- `tailscale0` is not trusted: each service opens its own ports on it.
  Exporters and internal APIs listen on the tailnet only.
- Each host has a fixed WireGuard UDP port, forwarded on the router
  (`fleet.inventory.nodes`, Ansible `host_vars`).
- Auth keys come from sops (`tailscale/auth_key`); Debian guests run
  `tailscale up` by hand.
- TCP MSS is clamped to the route MTU on `tailscale0` (nftables), and
  `tailscale-udp-optimize` turns on UDP GRO on the uplink.

Relayed (DERP) instead of direct: `TailscaleDERPRelaySpike` and friends.
Fix ladder: restart `tailscaled` → check router port forwards and DHCP
reservations → [reboot the router](../runbooks/router-reboot.md) on request.
DERP keepalives (~25 B/s) are normal, so the alerts need real volume.
