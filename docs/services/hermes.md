# Hermes Agent (`hermes.alexmayers.co.za`)

Nous Research's agent, in the [proxmox container](proxmox-container.md) as one
rootless Podman container (`podman-hermes`, user `hermes`, uid 2000). Its
shell commands run inside that container. Model: Anthropic (`hermes/env` in
`secrets/proxmox/`, `ANTHROPIC_API_KEY`).

- **Data:** `/var/lib/hermes/data` (the image's `/opt/data`): sessions,
  memories, skills, `.env`. Backed up with the container's `/var/lib`.
  `config.yaml` is Nix's (`services/hermes.nix`), copied in at every start.
- **Sign-in:** oauth2-proxy at the edge lets Keycloak group `hermes` through;
  then Hermes's own OIDC (Keycloak public client `hermes`, PKCE, redirect
  `https://hermes.alexmayers.co.za/auth/callback`). Both are set up by hand
  in Keycloak.
- **Network:** internet only. The host's firewall drops uid 2000's traffic to
  private, tailnet and local addresses (`roles/firewall`);
  `HermesEgressBlocked` fires on a drop.
- **Shell as hermes:** `systemd-run -M proxmox --uid=hermes -E
  XDG_RUNTIME_DIR=/run/user/2000 --pty bash`, then `podman exec -it hermes
  bash`.

Gotchas:
- Rootless Podman under nspawn needs `keyring = false`, no default sysctls
  and `--pid=host`: nspawn blocks keyctl, keeps `/proc/sys` read-only and
  covers parts of `/proc`, so a container can't mount its own. Hermes can
  see the container's process list (names and command lines only).
- The image is pinned by digest. To update, change the tag and digest
  together.
