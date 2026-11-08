{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.fleet.networkTesting;
  coordinator = ../scripts/iperf3-speedtest-coordinator.py;
in
{
  options.fleet.networkTesting = {
    enable = lib.mkEnableOption ''
      the coordinated iperf3 throughput mesh.

      This runs a root Python daemon on every participating host, wakes on a
      10-second boundary forever, and drives a full directed mesh of iperf3
      runs. WAN/cross-site pairs are capped at 120 Mbps. Enabled from
      config/observability.nix on every NixOS fleet host; Debian Proxmox
      guests install the same script via the monitoring role
      ([monitoring.md](../docs/monitoring.md)).
    '';
  };

  config = lib.mkIf cfg.enable {
    fleet.alwaysRestart = [ "iperf3-speedtest-coordinator" ];
    systemd.tmpfiles.rules = [
      "d /var/lib/prometheus-node-exporter 0775 root node-exporter -"
    ];

    systemd.services.iperf3-speedtest-coordinator = {
      description = "Coordinated iperf3 network throughput speedtest daemon";
      after = [
        "network-online.target"
        "tailscaled.service"
      ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      path = [
        pkgs.iperf3
        pkgs.python3
        pkgs.coreutils
      ];

      serviceConfig = {
        Type = "simple";
        Restart = "always";
        RestartSec = "10s";
        User = "root";
        # MagicDNS short name matches the mesh peer list in the script.
        Environment = [
          "FLEET_IPERF_NODE=%H"
          "FLEET_IPERF_PROM_DIR=/var/lib/prometheus-node-exporter"
          "FLEET_IPERF3_BIN=${pkgs.iperf3}/bin/iperf3"
        ];
        ExecStart = "${pkgs.python3}/bin/python3 -u ${coordinator}";
      };
    };
  };
}
