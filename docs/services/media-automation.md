# Media automation (arr stack)

[Proxmox container](proxmox-container.md), no VPN, `services/media.nix`. Arr DBs in
[Postgres](postgres.md), the rest in `/var/lib/<app>`; `hdd/media` at `/mnt/nfs/media`,
group `media` (setgid, umask 002). Sonarr, Radarr, Lidarr, Bazarr, Tdarr, SABnzbd: public behind
forward-auth (`<app> reader|editor|admin`; Tdarr, SABnzbd `admin` only); own login off (tailnet: open).

| App | Port | Does |
|---|---|---|
| Prowlarr | 9696 | Public indexers, minimum 5 seeders (set by hand), synced by tag: `tv` to Sonarr, `movies` to Radarr, `music` to Lidarr. Nyaa (anime) has both |
| Lidarr | 8686 | Music into `music` (artists imported by hand); same clients, SABnzbd category `music`. One profile, `Lossless` (set by hand): takes lossy ≥192k, upgrades to lossless. Daily `arr-missing-search` too, upgrades lossy on Sundays. Bam Bam Brown, Jackal & the Wind: not in MusicBrainz, copied in by hand, untracked. No Jellyfin connection: 3.1.6 calls `/mediabrowser`, which Jellyfin 12 dropped (3.2 fixes it); Jellyfin's folder watch finds new music |
| Sonarr / Radarr | 8989 / 7878 | Grab, upgrade, rename into `series` / `movies`; write NFOs, without the metadata URL (set by hand: it makes them invalid XML, which Jellyfin can't re-read); notify Jellyfin. Daily 10:00, `arr-missing-search` searches the backlog; Sundays, upgrades too. Sizes: `docs/decisions.md`. Shows never released in HD: Sonarr's `Best available` (adds 720p, Unknown) |
| qBittorrent | 8081, 41666 | Downloads to `/mnt/nfs/media/downloads`. Bound to 192.168.3.100; the router forwards 41666 TCP/UDP here (set by hand). 20 fast downloads at a time, up to 30 with slow ones (set by Nix at every start), in `.incomplete` = `ssd/torrents-incomplete` (400 GB quota, not snapshotted) until done; every minute `arr-torrent-speed` blocklists any under 500 KB/s for 5 min (3 with no seeders; 30 past 80%, or when nearly all are slow or the line is full) and its app searches again. It also blocklists Lidarr albums that fail to import (no close MusicBrainz match). Skips `*.exe`, `*.scr`, `*.lnk` and other executables (Excluded file names, set by hand: a fake episode was an `.exe`, 2026-12-18) |
| SABnzbd | 8085 | Usenet (Eweka). `/mnt/nfs/media/downloads/usenet/{incomplete,complete}`; `incomplete` is `ssd/usenet-incomplete`, not snapshotted; config is Nix, read-only (`services/sabnzbd.nix`); pauses below 2 TB free on `hdd`, 100 GB on `ssd`; warnings and errors in the journal, INFO only in `/var/lib/sabnzbd/logs` (a few hours) |
| Bazarr | 6767 | External English `.srt`, full and forced, from no-account providers; ignores PGS tracks |
| Tdarr | 8265, 8266 | Rewrites the library in place: audio and subtitles every client plays, over-budget video to HEVC ([tdarr.md](tdarr.md)) |

Gotchas:
- Cloudflare-fronted indexers (1337x, Torrent Downloads, EZTV) beat FlareSolverr: all removed, FlareSolverr too. A disabled one makes Prowlarr 429.
- A blocklist entry covers one indexer's copy: Sonarr re-grabbed Joy of Painting S15's BOBROSS from another.
  Listen first: S15E09, E10, E12 and E13 came tagged German but speak English (tags fixed by hand; a new grab brings the wrong one back).
- English only: `Not English` scores -10000, except in `Ultra-HD (original language)` and the two
  anime profiles; they score `Foreign subs` (FR/IT tags) -10000, the anime ones `Netflix` too (One
  Piece's seasons differ from TVDB). Put every non-English original on one (untagged = original). Radarr takes 1080p.
- Sonarr's series type `anime` searches by absolute number (`Arcane 10`): Arcane, a standard show, found nothing.
- Deleting a series in Sonarr leaves its downloads in SABnzbd, which fetches them all and can't import them
  (315 jobs, ~780 GB, 2026-12-22): remove them in Activity > Queue first.
- API bulk file deletes take every path from the first file's movie/series: one per call.
- `AI upscale or interpolated` (AIUP, AI upscaled/enhanced, `Ai` beside the resolution, 48–120 FPS,
  SVP/RIFE) scores -10000 in every Radarr and Sonarr profile: "2160p.Ai" fakes got grabbed.
- qBittorrent's DHT needs the host's raised UDP buffers (`roles/nixos_container`).
- Usenet is preferred over an equal torrent, but torrents don't wait (delay profiles, set by hand).
