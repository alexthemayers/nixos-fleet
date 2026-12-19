# SABnzbd, the Usenet downloader (Eweka). Web UI :8085, tailnet only (the
# host firewall); Sonarr and Radarr add jobs over its API. Downloads land in
# hdd/media's downloads folder beside qBittorrent's, so an import is a rename
# on the same dataset, not a copy. docs/services/media-automation.md
{ config, lib, ... }:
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
        host_whitelist = "proxmox";
        download_dir = "${dir}/incomplete";
        complete_dir = "${dir}/complete";
        # Pause below 2 TB free (hdd ~91% full, past ZfsPoolAlmostFull's 90%),
        # and resume once there is room: Radarr can queue more than the pool
        # holds (docs/decisions.md).
        download_free = "2T";
        fulldisk_autoresume = 1;
        permissions = "775";
        cache_limit = "256M";
      };
      # Eweka: unlimited plan, NL servers. A block account on another
      # backbone goes here later with a higher priority number. Each
      # connection carries ~2.7 Mbit/s over the 155 ms route to NL: 30 gave
      # 9.4 MB/s, 50 (the plan's limit) 16-17 MB/s (2026-12-13).
      servers."news.eweka.nl" = {
        name = "news.eweka.nl";
        displayname = "Eweka";
        host = "news.eweka.nl";
        port = 563;
        ssl = true;
        connections = 50;
        priority = 0;
        username = "@eweka_username@";
        password = "@eweka_password@";
      };
      # Sonarr, Radarr and Lidarr send these; each finishes in its own folder.
      categories = {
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
      Restart = "on-failure";
      # Grows with the queue: 695M anonymous at ~2,900 jobs (15.7 TB) swapped
      # 1,480 pages/s at the old 768M (2026-12-16). Twice that peak.
      MemoryHigh = "1536M";
      MemoryMax = "2G";
      # On stop it writes every job's admin files over NFS: 71s for ~2,800
      # jobs (2026-12-17), close to the 90s default. Grows with the queue.
      TimeoutStopSec = "5min";
    };
  };

  systemd.tmpfiles.rules = [
    "d ${dir} 2775 sabnzbd media -"
    "d ${dir}/incomplete 2775 sabnzbd media -"
    "d ${dir}/complete 2775 sabnzbd media -"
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
