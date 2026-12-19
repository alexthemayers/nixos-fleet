# Invidious (`invidious.alexmayers.co.za`)

A YouTube front end, in the [proxmox container](proxmox-container.md):
nixpkgs' Invidious on `127.0.0.1:3800` and upstream's companion image
(`podman-invidious-companion`, `:8282`), which talks to YouTube and plays
the video; rootless Podman as `invidious-companion` (uid 2003).

- **Data:** DB `invidious` (socket, peer auth): accounts, subscriptions,
  history. Nothing else worth keeping.
- **Sign-in:** the edge lets in group `invidious user`; then Invidious'
  own accounts (registration open behind the gate).
- **Secrets:** none in sops. The module makes `hmac_key` in
  `/var/lib/private/invidious`; `invidious-companion-key` makes the shared
  companion key in `/var/lib/invidious-companion` at first start.
- **DNS:** A record `invidious` → `154.65.111.172`, set by hand at xneelo.

Gotchas:
- Patched in Nix for iv-org/invidious#6018 (no `storyboards` → empty
  `/api/v1/videos`). When a bump fails on `--replace-fail`, drop the patch.
- The module restarts Invidious every hour (upstream's advice); a request
  then can fail once.
- YouTube's bot check ("Sign in to confirm you're not a bot") is per IP:
  it stops Invidious and Pinchflat alike (alert `YoutubeBlocked`, from the
  companion's counters). Bump the companion image first, and slow Pinchflat.
  No bot check in Pinchflat's log means it isn't the IP: an upstream PO-token
  bug did this for weeks (iv-org/invidious-companion#413, Dec 2026).
- The companion's container runs under `user@2003.service`, not
  `podman-invidious-companion`: its memory cap and graphs are there.
  Restarting `user@2003` stops the companion cleanly: start it again after.
- compress-proxy sends `/companion/` to the companion, unbuffered.
