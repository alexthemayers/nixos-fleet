# Roll back a NixOS host

The proxmox container: `scripts/deploy-container.sh rollback` on the host.
The rest of this page is for deploy-rs hosts.

> - `nixos-rebuild --rollback` is broken here (no `nixos-config` on
>   `NIX_PATH`). Use the `system-N-link` form.
> - The next `make deploy-host` pushes git and undoes the rollback. Revert in
>   git first.

1. List generations:
   `ssh root@<host> nix-env --list-generations --profile /nix/var/nix/profiles/system`
2. Activate one:
   `ssh root@<host> /nix/var/nix/profiles/system-<N>-link/bin/switch-to-configuration switch`
3. SSH dead: use the provider's serial/VNC console (xcloud) or the physical
   console (`gaming`) and run step 2 there.

Gotcha: after a deploy-rs auto-rollback, `/run/current-system` can still name
the rolled-back generation, so `deploy-host.sh` says "already running" and
skips. Check the unit's real binary and redeploy with `FORCE_SWITCH=1`.
