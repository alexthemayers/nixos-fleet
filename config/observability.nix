{
  pkgs,
  config,
  lib,
  ...
}:
let
  hostName = config.networking.hostName;
  postgresLogs = config.services.postgresql.enable;
  # Shared with the Proxmox host (roles/vector) through config/vector/.
  # @host@ is the only per-host substitution. Both remaps put the Loki
  # labels in .labels, structured metadata in .meta and the line in .message
  # (loki-sink.json).
  journalRemap = lib.replaceStrings [ "@host@" ] [ hostName ] (
    builtins.readFile ./vector/journal-remap.vrl
  );
  lokiSinkCommon = builtins.fromJSON (builtins.readFile ./vector/loki-sink.json);
  # The line is Postgres's own JSON (jsonlog), as written.
  postgresRemap = ''
    fields = {}
    parsed, err = parse_json(.message)
    if err == null && is_object(parsed) {
      fields = object!(parsed)
    }
    # Postgres's own time, not when Vector read the file. log_timezone is
    # GMT; Vector's local zone is not, so spell the offset out.
    ts, err = parse_timestamp(replace(string(fields.timestamp) ?? "", " GMT", " +0000"), "%Y-%m-%d %H:%M:%S%.3f %z")
    if err != null {
      ts = now()
    }
    severity = downcase(string(fields.error_severity) ?? "")
    names = {
      "log": "info", "info": "info", "notice": "notice", "warning": "warning",
      "error": "error", "fatal": "critical", "panic": "critical",
    }
    level = "info"
    if starts_with(severity, "debug") {
      level = "debug"
    }
    level = string(get(names, [severity]) ?? null) ?? level
    . = {
      "timestamp": ts,
      "labels": { "host": "${hostName}", "service": "postgres" },
      "meta": { "level": level },
      "message": string(.message) ?? "",
    }
  '';
in
{
  imports = [
    ./network-testing.nix
  ];

  fleet.networkTesting.enable = true;

  environment.systemPackages = [
    pkgs.iperf3
  ];
  services.iperf3 = {
    enable = true;
  };

  # Exporters and iperf3 peak under 40M (2026-12-08). gaming turns some off:
  # only cap units that exist, or the cap alone defines an empty unit.
  systemd.services.iperf3 = lib.mkIf config.services.iperf3.enable {
    serviceConfig.MemoryHigh = "64M";
    serviceConfig.MemoryMax = "128M";
  };
  systemd.services.prometheus-node-exporter =
    lib.mkIf config.services.prometheus.exporters.node.enable
      {
        serviceConfig.MemoryHigh = "64M";
        serviceConfig.MemoryMax = "128M";
      };
  systemd.services.prometheus-systemd-exporter =
    lib.mkIf config.services.prometheus.exporters.systemd.enable
      {
        serviceConfig.MemoryHigh = "64M";
        serviceConfig.MemoryMax = "128M";
      };

  services.prometheus.exporters = {
    node = {
      enable = true;
      enabledCollectors = [
        "systemd"
        "ethtool"
      ];
      extraFlags = [
        "--collector.textfile.directory=/var/lib/prometheus-node-exporter"
        "--collector.ethtool.device-include=^eth0$"
      ];
      # openFirewall emits an nftables accept with no interface match, which
      # exposes 9100 on the public NIC of the cloud VMs. Scraping is allowed
      # only on tailscale0 via the interface rules below.
      openFirewall = false;
    };
    systemd = {
      enable = true;
      # Off by default upstream; without it systemd_service_restart_total does
      # not exist and a crash-looping unit is invisible to alerting.
      extraFlags = [ "--systemd.collector.enable-restart-count" ];
    };
  };

  # Fleet-wide scrape and probe listeners. Explicit because tailscale0 is not a
  # trusted interface: without these, Prometheus goes dark.
  networking.firewall.interfaces."tailscale0".allowedTCPPorts = [
    9100 # node exporter
    9558 # systemd exporter
    9374 # smokeping_prober
    9598 # Vector prometheus_exporter
    5201 # iperf3 (on-demand; the coordinated mesh is opt-in)
  ];

  # Journal + postgres JSON → Loki. Vector is Rust; a Loki outage is a disk
  # buffer, not a Go heap.
  services.vector = {
    enable = true;
    journaldAccess = true;
    settings = {
      data_dir = "/var/lib/vector";
      sources = {
        journald = {
          type = "journald";
          current_boot_only = false;
          journalctl_path = "${pkgs.systemd}/bin/journalctl";
        };
        internal_metrics = {
          type = "internal_metrics";
        };
      }
      // lib.optionalAttrs postgresLogs {
        postgres = {
          type = "file";
          include = [ "/var/lib/postgresql/17/log/*.json" ];
          ignore_older_secs = 43200;
          read_from = "beginning";
        };
      };
      transforms = {
        journal_remap = {
          type = "remap";
          inputs = [ "journald" ];
          source = journalRemap;
        };
      }
      // lib.optionalAttrs postgresLogs {
        postgres_remap = {
          type = "remap";
          inputs = [ "postgres" ];
          source = postgresRemap;
        };
      };
      sinks = {
        loki = lokiSinkCommon // {
          inputs = [
            "journal_remap"
          ]
          ++ lib.optionals postgresLogs [ "postgres_remap" ];
          endpoint = "http://proxmox:3100";
        };
        prometheus_exporter = {
          type = "prometheus_exporter";
          inputs = [ "internal_metrics" ];
          address = "0.0.0.0:9598";
        };
      };
    };
  };
  systemd.services.vector.wants = [ "network-online.target" ];
  systemd.services.vector.after = [
    "network-online.target"
    "tailscaled.service"
  ];
  systemd.services.vector.serviceConfig.MemoryMax = "256M";
  systemd.services.vector.serviceConfig.MemoryHigh = "192M";

  # nixpkgs exporter. It resolves every target once at startup and exits 1 on a
  # miss. A switch that bumps Tailscale restarts tailscaled, MagicDNS is
  # briefly gone, the restarted exporter misses a name, and
  # switch-to-configuration counts the unit in auto-restart as failed, so
  # deploy-rs rolled xcloud-caddy back (2026-11-08). Restart=always and
  # after=nss-lookup do not cover that. restartIfChanged = false leaves the
  # running exporter alone through the switch; restart it after the switch
  # (docs/runbooks/updates.md).
  services.prometheus.exporters.smokeping = {
    enable = true;
    listenAddress = "0.0.0.0";
    pingInterval = "1s";
    openFirewall = false;
    # gaming is a desktop that sleeps: not pinged or scraped.
    hosts = lib.remove "gaming" config.fleet.inventory.nixosHosts ++ [
      "1.1.1.1"
      "proxmox"
    ];
  };
  systemd.services.prometheus-smokeping-exporter = {
    wants = lib.mkForce [ "network-online.target" ];
    after = lib.mkForce [
      "network-online.target"
      "tailscaled.service"
      "systemd-resolved.service"
      "nss-lookup.target"
    ];
    restartIfChanged = false;
    serviceConfig.Restart = "always";
    serviceConfig.RestartSec = "10s";
    serviceConfig.MemoryHigh = "64M";
    serviceConfig.MemoryMax = "128M";
  };

}
