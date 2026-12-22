# SABnzbd, the Usenet downloader (Eweka). Web UI :8085 on the tailnet, and
# sabnzbd.alexmayers.co.za behind forward-auth; the arrs add jobs over its API. It downloads to
# ssd/usenet-incomplete (bound over ${dir}/incomplete) and unpacks into
# hdd/media's downloads folder beside qBittorrent's, so an import is a rename
# on the same dataset, not a copy. docs/services/media-automation.md
{
  config,
  lib,
  pkgs,
  ...
}:
let
  dir = "/mnt/nfs/media/downloads/usenet";
  secret = name: config.sops.secrets."sabnzbd/${name}".path;
in
{
  # Read by the unit's preStart (as sabnzbd), which writes them into the ini.
  sops.secrets =
    lib.genAttrs
      [
        "sabnzbd/eweka_username"
        "sabnzbd/eweka_password"
        "sabnzbd/eweka2_username"
        "sabnzbd/eweka2_password"
        "sabnzbd/api_key"
        "sabnzbd/nzb_key"
      ]
      (_: {
        owner = "sabnzbd";
        restartUnits = [ "sabnzbd.service" ];
      });

  services.sabnzbd = {
    enable = true;
    # Primary group media, so its job folders are media's: Sonarr and Radarr
    # (group media) must move files out of them on import.
    group = "media";
    secretValues = {
      "@eweka_username@" = secret "eweka_username";
      "@eweka_password@" = secret "eweka_password";
      "@eweka2_username@" = secret "eweka2_username";
      "@eweka2_password@" = secret "eweka2_password";
      "@api_key@" = secret "api_key";
      "@nzb_key@" = secret "nzb_key";
    };
    settings = {
      misc = {
        host = "0.0.0.0";
        port = 8085;
        api_key = "@api_key@";
        nzb_key = "@nzb_key@";
        # A request by name must use one of these Host headers.
        host_whitelist = "proxmox, sabnzbd.alexmayers.co.za";
        # Edge requests carry the client's public IP in X-Forwarded-For,
        # which SABnzbd would refuse; they reach it from 127.0.0.1 (the
        # compress proxy), behind forward-auth.
        verify_xff_header = 0;
        download_dir = "${dir}/incomplete";
        complete_dir = "${dir}/complete";
        # Pause below 2 TB free on hdd (~91% full, past ZfsPoolAlmostFull's
        # 90%), and resume once there is room: Radarr can queue more than the
        # pool holds (docs/decisions.md). 100 GB on ssd, which Postgres shares.
        complete_free = "2T";
        download_free = "100G";
        fulldisk_autoresume = 1;
        permissions = "775";
        # Rides out disk stalls: with its cache full SABnzbd slows the download.
        cache_limit = "1G";
        # nixpkgs pins 4, so SABnzbd's step 5 ran on every start and reset
        # pipelining_requests to 1.
        config_conversion_version = 5;
        # The ini is read-only. SABnzbd sets these itself when they are
        # missing, then fails to save them every 30 s, for ever.
        fixed_ports = 1;
        direct_unpack = 1;
        direct_unpack_tested = 1;
      };
      # Eweka: unlimited plan, NL servers. A block account on another
      # backbone goes here later with a higher priority number. Each
      # connection carries ~2.7 Mbit/s over the 155 ms route to NL: 30 gave
      # 9.4 MB/s, 50 (the plan's limit) 16-17 MB/s (2026-12-13).
      servers."news.eweka.nl" = {
        name = "news.eweka.nl";
        # nixpkgs writes its default, null, as "None": "expiring in 0 days".
        expire_date = "";
        displayname = "Eweka";
        host = "news.eweka.nl";
        port = 563;
        ssl = true;
        connections = 50;
        # Articles requested ahead per connection: SABnzbd advises 5-10
        # above 50 ms, and NL is 157 ms away. 1 to 8: 16 to 26 MB/s
        # (2026-12-21).
        pipelining_requests = 8;
        priority = 0;
        username = "@eweka_username@";
        password = "@eweka_password@";
      };
      # A second Eweka account: connections are capped at 50 per account and
      # each one is held back by the route to NL, so more connections, more speed.
      servers."news.eweka.nl-2" = {
        name = "news.eweka.nl-2";
        expire_date = "";
        displayname = "Eweka 2";
        host = "news.eweka.nl";
        port = 563;
        ssl = true;
        connections = 50;
        pipelining_requests = 8;
        priority = 0;
        username = "@eweka2_username@";
        password = "@eweka2_password@";
      };
      # Sonarr, Radarr and Lidarr send these; each finishes in its own folder.
      categories = {
        # The default. Without it SABnzbd adds its own categories at start:
        # they replace tv and movies, folders lost, and can't be saved.
        "*" = {
          name = "*";
          order = 0;
          pp = 3;
          script = "None";
          priority = 0;
        };
        tv = {
          name = "tv";
          dir = "tv";
        };
        movies = {
          name = "movies";
          dir = "movies";
        };
        music = {
          name = "music";
          dir = "music";
        };
      };
    };
  };

  systemd.services.sabnzbd = {
    unitConfig.RequiresMountsFor = [ "/mnt/nfs/media" ];
    serviceConfig = {
      # Like the arr apps that write the library: files 775/664.
      UMask = "0002";
      # In the foreground, not nixpkgs' -d: a daemon logs only to its own
      # files, and systemd doesn't know its main process, so it never sees a
      # crash to restart. INFO (~24k lines an hour) stays in
      # /var/lib/sabnzbd/logs, which holds a few hours.
      Type = lib.mkForce "exec";
      # Its launcher is a shell that stays; it must ignore TERM, or systemd
      # signals SABnzbd twice, in the middle of saving its queue.
      ExecStart = lib.mkForce (
        pkgs.writeShellScript "sabnzbd-foreground" ''
          trap "" TERM
          exec ${lib.getExe config.services.sabnzbd.package} --console -f /var/lib/sabnzbd/sabnzbd.ini
        ''
      );
      LogFilterPatterns = "~::INFO::";
      Restart = "on-failure";
      # Grows with the queue and the articles in flight: 100 connections
      # with pipelining 8 sat at the old 1536M, 1.9G swapped and ~50% I/O
      # stall, down to 9.6 MB/s (2026-12-21).
      MemoryHigh = "4G";
      MemoryMax = "5G";
      # On stop it writes every job's admin files over NFS: 71s for ~2,800
      # jobs (2026-12-17), close to the 90s default. Grows with the queue.
      TimeoutStopSec = "5min";
    };
  };

  systemd.tmpfiles.rules = [
    "d ${dir} 2775 sabnzbd media -"
    "d ${dir}/incomplete 2775 sabnzbd media -"
    "d ${dir}/complete 2775 sabnzbd media -"
    # Radarr and Sonarr complain while their folder is missing.
    "d ${dir}/complete/tv 2775 sabnzbd media -"
    "d ${dir}/complete/movies 2775 sabnzbd media -"
    "d ${dir}/complete/music 2775 sabnzbd media -"
  ];

  # Metrics, loopback only (Prometheus job sabnzbd).
  services.prometheus.exporters.exportarr-sabnzbd = {
    enable = true;
    port = 9710;
    url = "http://127.0.0.1:8085";
    apiKeyFile = secret "api_key";
    environment.INTERFACE = "127.0.0.1";
  };
}
