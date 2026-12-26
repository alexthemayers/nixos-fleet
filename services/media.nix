# The arr stack. Databases are the container's Postgres (socket, peer auth);
# config is local (/var/lib/<app>). The library
# and downloads are the hdd/media dataset, bound in at /mnt/nfs/media. Every
# app that writes there is in group `media`, with a group-writable umask; the
# library's directories are setgid media. docs/services/media-automation.md
{ lib, pkgs, ... }:
let
  # Caps: peak = 75% of MemoryHigh (docs/decisions.md).
  limits = high: max: {
    unitConfig.RequiresMountsFor = [ "/mnt/nfs/media" ];
    serviceConfig.MemoryHigh = high;
    serviceConfig.MemoryMax = max;
  };
  # The apps that write to the library: group media, group-writable files.
  writesMedia = {
    serviceConfig.SupplementaryGroups = [ "media" ];
    serviceConfig.UMask = lib.mkForce "0002";
  };
  # Sonarr, Radarr, Prowlarr: database <app> on the socket (peer auth). No
  # log database: their logs are in the journal.
  servarrPostgres = name: {
    postgres = {
      host = "/run/postgresql";
      port = 5432;
      user = name;
      maindb = name;
    };
    log.dbEnabled = false;
  };
  onPostgres = {
    after = [ "postgresql.target" ];
    requires = [ "postgresql.target" ];
  };
  # exportarr on loopback :port for the app on :appPort.
  exportarr = port: appPort: {
    enable = true;
    inherit port;
    url = "http://127.0.0.1:${toString appPort}";
    environment = {
      INTERFACE = "127.0.0.1";
      CONFIG = "%d/config.xml";
      LOG_LEVEL = "warn"; # info logs every API call, dozens a minute
    };
  };
  # Most torrents are held back by their few seeders, so several run at once: 10
  # fast ones, and one under 500 KiB/s for a minute gives its slot to the next
  # (up to 15 at once) until arr-torrent-speed removes it. Not more: finished
  # ones move to the HDDs one at a time at 4-31 MB/s, and with 20 (30) the 400 GB
  # ssd/torrents-incomplete (now 600, over downloads/.incomplete) filled up and
  # every download stopped (2026-12-22).
  qbittorrentSettings = {
    max_active_downloads = 10;
    max_active_torrents = 15;
    dont_count_slow_torrents = true;
    slow_torrent_dl_rate_threshold = 500; # KiB/s
    slow_torrent_inactive_timer = 60; # seconds
    max_connec = 2000;
    connection_speed = 100; # new peers tried per second
  };
in
{
  # Tdarr's flow (services/tdarr/).
  imports = [ ./tdarr ];

  # Tdarr's package needs HandBrake (our flow doesn't), and HandBrake doesn't
  # build on ffmpeg 8.1.4: NixOS/nixpkgs#607318. Drop this once that is closed.
  nixpkgs.overlays = [
    (final: prev: {
      handbrake = prev.handbrake.override {
        ffmpeg_8-full = prev.ffmpeg_8-full.override {
          version = "8.1.3";
          hash = "sha256-i2R/HKonZwmkqWWy2U5eY5zSMx1rPkXNHPljN3qUiKQ=";
        };
      };
    })
  ];

  users.groups.media = { };

  # Login is the edge's forward-auth: "External" turns off their own form.
  # The API still needs the key.
  services.sonarr = {
    enable = true; # :8989
    settings = servarrPostgres "sonarr" // {
      auth.method = "External";
    };
  };
  services.radarr = {
    enable = true; # :7878
    settings = servarrPostgres "radarr" // {
      auth.method = "External";
    };
  };
  services.lidarr = {
    enable = true; # :8686
    settings = servarrPostgres "lidarr" // {
      auth.method = "External";
    };
  };
  services.prowlarr = {
    enable = true; # :9696
    settings = servarrPostgres "prowlarr";
  };
  services.bazarr.enable = true; # :6767
  services.qbittorrent = {
    enable = true;
    webuiPort = 8081;
    torrentingPort = 41666;
  };

  # Web UI :8265, server :8266. State restored from the old guest (2026-12-06).
  # Its flow, Fleet media v3 (services/tdarr/), rewrites Movies and Series in
  # place, re-encoding only over-budget video on the iGPU (hevc_qsv). Its
  # cache is /mnt/nfs/media/tdarr-cache, on hdd/media like the library (the
  # setting lives in Tdarr's database): replacing an original is then a
  # rename, not a 20 GiB copy, whose write buffers burst to 37 GiB (2026-12-13).
  # Tdarr and unrar are unfree; the container allows only these.
  nixpkgs.config.allowUnfreePredicate =
    pkg:
    builtins.elem (lib.getName pkg) [
      "tdarr"
      "tdarr-server"
      "tdarr-node"
      # SABnzbd unpacks Usenet releases, which are mostly RAR (services/sabnzbd.nix).
      "unrar"
    ];
  services.tdarr = {
    enable = true;
    libraryDir = [ "/mnt/nfs/media" ];
    nodes.main = {
      startPaused = false;
      workers = {
        # The iGPU has two video engines; one worker left one idle.
        transcodeGPU = 2;
        transcodeCPU = 0;
        healthcheckGPU = 1;
        healthcheckCPU = 1;
      };
    };
  };

  systemd.services = {
    # 1444M of its own with a ~2,300-item queue, at a 1536M cap (2026-12-22).
    sonarr = lib.foldl lib.recursiveUpdate (limits "2048M" "2560M") [
      writesMedia
      onPostgres
    ];
    # 1174M peak, 1083M its own (2026-12-26).
    radarr = lib.foldl lib.recursiveUpdate (limits "1568M" "1960M") [
      writesMedia
      onPostgres
    ];
    # Not measured yet: re-size from its 7-day peak (docs/decisions.md).
    lidarr = lib.foldl lib.recursiveUpdate (limits "512M" "640M") [
      writesMedia
      onPostgres
    ];
    prowlarr = lib.recursiveUpdate (limits "352M" "448M") onPostgres;
    bazarr = lib.foldl lib.recursiveUpdate (limits "512M" "640M") [
      writesMedia
      onPostgres
      {
        environment = {
          POSTGRES_ENABLED = "true";
          POSTGRES_HOST = "/run/postgresql";
          POSTGRES_PORT = "5432";
          POSTGRES_DATABASE = "bazarr";
          POSTGRES_USERNAME = "bazarr";
        };
      }
    ];
    # Internet peers reach qBittorrent (router forward, roles/firewall), so it
    # may write only its state and the downloads folder.
    qbittorrent = lib.recursiveUpdate (limits "672M" "864M") (
      lib.recursiveUpdate writesMedia {
        # Its own config file must stay writable, so these are set over its API
        # at every start; a change in the UI lasts until then.
        postStart = ''
          ${pkgs.curl}/bin/curl -fsS --retry 30 --retry-delay 1 --retry-connrefused \
            --data-urlencode json=${lib.escapeShellArg (builtins.toJSON qbittorrentSettings)} \
            http://127.0.0.1:8081/api/v2/app/setPreferences
        '';
        serviceConfig = {
          ProtectSystem = lib.mkForce "strict";
          ReadWritePaths = [
            "/var/lib/qBittorrent"
            "/mnt/nfs/media/downloads"
          ];
          PrivateTmp = lib.mkForce true;
          Restart = "on-failure";
        };
      }
    );
    # Scans of new downloads: at its 1408M cap, 1208M its own (2026-12-26).
    tdarr-server = lib.recursiveUpdate (lib.recursiveUpdate (limits "2048M" "2560M") writesMedia) {
      # The module's sandbox allows only the library.
      serviceConfig.ReadWritePaths = [ "/mnt/nfs/media/tdarr-cache" ];
    };
    # Around the clock (operator, 2026-12-15): the package throttles when hot.
    # Fleet media v3 peaked at 1133M (999M its own) over its first 3 days
    # (2026-12-19); the 6G was for v2's VMAF scoring. Re-size from the 7-day peak.
    tdarr-node-main = lib.recursiveUpdate (lib.recursiveUpdate (limits "2048M" "2560M") writesMedia) {
      # The flow re-injects HDR10+ and Dolby Vision after an encode (mkvmerge
      # comes with the package).
      path = [
        pkgs.hdr10plus_tool
        pkgs.dovi-tool
      ];
      serviceConfig.ReadWritePaths = [ "/mnt/nfs/media/tdarr-cache" ];
      # Its launcher sometimes exits 255 on SIGTERM (5 of ~25 stops,
      # 2026-12-10..17), failing a clean stop. Always restart, so a crash
      # that exits 255 still comes back.
      serviceConfig.SuccessExitStatus = [ 255 ];
      serviceConfig.Restart = lib.mkForce "always";
      serviceConfig.SupplementaryGroups = [
        "media"
        "render" # /dev/dri for QSV
        "video"
      ];
    };
  };
  # The flow replaces originals in place; hdd/media's daily 23:30 snapshot
  # keeps for 7 days those that were there at 23:30 (else Radarr re-downloads).
  # Setgid media: Tdarr can't chown (it runs as tdarr), so its outputs take
  # the library's group from the directory instead.
  systemd.tmpfiles.rules = [ "d /mnt/nfs/media/tdarr-cache 2775 tdarr media -" ];

  # Sonarr, Radarr and Lidarr only watch RSS for new releases; nothing searches
  # the backlog. Daily, in each: "Search All Missing" (monitored items). Most of
  # a run is Lidarr's, one search per album (1069 on 2026-12-22). The API key
  # goes to curl on stdin, never on its command line.
  systemd.services.arr-missing-search = {
    after = [
      "sonarr.service"
      "radarr.service"
      "lidarr.service"
    ];
    path = [
      pkgs.curl
      pkgs.gnused
      pkgs.jq
    ];
    serviceConfig.Type = "oneshot";
    script = ''
      # api <config.xml> <port> <method> <path> [json body]
      api() {
        version=v3
        if [ "$2" = 8686 ]; then version=v1; fi # Lidarr
        key=$(sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' "$1")
        body=()
        if [ -n "''${5:-}" ]; then body=(-d "$5"); fi
        printf 'header = "X-Api-Key: %s"\n' "$key" |
          curl -fsS -K - -H 'Content-Type: application/json' -X "$3" "''${body[@]}" \
            "http://127.0.0.1:$2/api/$version/$4"
      }
      # search <config.xml> <port> <search command>
      search() {
        api "$1" "$2" POST command "{\"name\":\"$3\",\"monitored\":true}" >/dev/null
      }
      search /var/lib/sonarr/.config/NzbDrone/config.xml 8989 MissingEpisodeSearch
      search /var/lib/radarr/.config/Radarr/config.xml 7878 MissingMoviesSearch
      search /var/lib/lidarr/.config/Lidarr/config.xml 8686 MissingAlbumSearch
      # Sundays, upgrades too: Ultra-HD takes 1080p when no 4K passes, and the
      # RSS feed only brings new releases, so nothing else goes back for the 4K.
      # Lidarr: lossy grabs go back for lossless.
      if [ "$(date +%u)" = 7 ]; then
        api /var/lib/sonarr/.config/NzbDrone/config.xml 8989 POST command \
          '{"name":"CutoffUnmetEpisodeSearch","monitored":true}' >/dev/null
        api /var/lib/radarr/.config/Radarr/config.xml 7878 POST command \
          '{"name":"CutoffUnmetMoviesSearch","filterKey":"monitored","filterValue":"true"}' >/dev/null
        api /var/lib/lidarr/.config/Lidarr/config.xml 8686 POST command \
          '{"name":"CutoffUnmetAlbumSearch","monitored":true}' >/dev/null
      fi
    '';
  };
  systemd.timers.arr-missing-search = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "*-*-* 10:00:00";
  };

  # Every minute: a torrent under 500 KB/s for 5 min of its turn (30 min past
  # 80%, 3 min with no seeders) is removed, blocklisted, and its app searches
  # for another release.
  systemd.services.arr-torrent-speed = {
    after = [
      "qbittorrent.service"
      "sonarr.service"
      "radarr.service"
      "lidarr.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.python3}/bin/python3 ${../scripts/arr-torrent-speed.py}";
    };
  };
  systemd.timers.arr-torrent-speed = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "*:*";
    timerConfig.AccuracySec = "1s";
  };

  # What exportarr can't show: Usenet imports that wait, downloads whose series
  # is gone, the same release grabbed again and again (textfile arr.prom).
  systemd.services.arr-telemetry = {
    after = [
      "sonarr.service"
      "radarr.service"
      "lidarr.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.python3}/bin/python3 ${../scripts/arr-telemetry.py}";
      DynamicUser = true;
      # Writes /var/lib/prometheus-node-exporter (0775 root:node-exporter).
      SupplementaryGroups = [ "node-exporter" ];
      ReadWritePaths = [ "/var/lib/prometheus-node-exporter" ];
      LoadCredential = [
        "sonarr.xml:/var/lib/sonarr/.config/NzbDrone/config.xml"
        "radarr.xml:/var/lib/radarr/.config/Radarr/config.xml"
        "lidarr.xml:/var/lib/lidarr/.config/Lidarr/config.xml"
      ];
      # Peaked at 42M (5,800 Sonarr grabs in 7 days).
      MemoryHigh = "64M";
      MemoryMax = "80M";
      MemorySwapMax = 0;
    };
  };
  systemd.timers.arr-telemetry = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "hourly";
  };

  # Metrics, loopback only; Prometheus is in this container (jobs sonarr,
  # radarr, prowlarr, qbittorrent). exportarr takes the API key from the app's
  # own config.xml, handed over as a credential: no copy in sops or the store.
  services.prometheus.exporters = {
    exportarr-sonarr = exportarr 9707 8989;
    exportarr-radarr = exportarr 9708 7878;
    exportarr-prowlarr = exportarr 9709 9696;
    exportarr-lidarr = exportarr 9711 8686;
  };
  systemd.services.prometheus-exportarr-sonarr-exporter.serviceConfig.LoadCredential =
    lib.mkForce "config.xml:/var/lib/sonarr/.config/NzbDrone/config.xml";
  systemd.services.prometheus-exportarr-radarr-exporter.serviceConfig.LoadCredential =
    lib.mkForce "config.xml:/var/lib/radarr/.config/Radarr/config.xml";
  systemd.services.prometheus-exportarr-lidarr-exporter.serviceConfig.LoadCredential =
    lib.mkForce "config.xml:/var/lib/lidarr/.config/Lidarr/config.xml";
  systemd.services.prometheus-exportarr-prowlarr-exporter.serviceConfig.LoadCredential =
    lib.mkForce "config.xml:/var/lib/prowlarr/config.xml";
  # qBittorrent skips the login for localhost, so no password is needed.
  systemd.services.qbittorrent-exporter = {
    wantedBy = [ "multi-user.target" ];
    after = [ "qbittorrent.service" ];
    environment = {
      QBITTORRENT_BASE_URL = "http://127.0.0.1:8081";
      EXPORTER_HOST = "127.0.0.1";
      EXPORTER_PORT = "8090";
    };
    serviceConfig = {
      ExecStart = lib.getExe pkgs.prometheus-qbittorrent-exporter;
      DynamicUser = true;
      Restart = "always";
      MemoryHigh = "24M";
      MemoryMax = "32M";
    };
  };
}
