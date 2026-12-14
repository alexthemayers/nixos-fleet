# Pinchflat (`pinchflat.alexmayers.co.za`)

Downloads YouTube channels and playlists into the media library, in the
[proxmox container](proxmox-container.md): the Pinchflat-NGX fork (nixpkgs
marks the original insecure) on `:8945`, built with `DATABASE_ADAPTER=postgres`.

- **Data:** DB `pinchflat` (socket, peer auth): sources, media, settings.
  Videos in `/mnt/nfs/media/youtube` (`hdd/media`, group `media`); add it
  to Jellyfin as a library by hand. Metadata and logs in `/var/lib/pinchflat`.
- **Sign-in:** the edge lets in group `pinchflat user`; Pinchflat has no
  accounts. From the tailnet `proxmox:8945` is open, like the arr apps.
- **Secrets:** `SECRET_KEY_BASE` only signs cookies: `pinchflat-secret`
  makes `/var/lib/pinchflat/secret.env` at first start (not in sops).
- **DNS:** A record `pinchflat` → `154.65.111.172`, set by hand at xneelo.

Gotchas:
- A video YouTube refuses (bot check) is marked done, error kept on it:
  only `YoutubeBlocked` sees that. `PinchflatDownloadsFailing` counts the
  retried failures. Metrics on `/metrics`, hidden from the edge.
- Its daily yt-dlp self-update fails (`:erofs`, the Nix store); yt-dlp
  comes with nixpkgs bumps. No policy turns it off.
