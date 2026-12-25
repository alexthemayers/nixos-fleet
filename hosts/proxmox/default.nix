# The NixOS container `proxmox` on the Proxmox host (systemd-nspawn, host
# network). The host itself is Debian and Ansible (roles/nixos_container);
# this is everything that runs inside. docs/services/proxmox-container.md
{ lib, pkgs, ... }:
{
  imports = [
    ../../services/compress-proxy.nix
    ../../services/postgres.nix
  ];

  boot.isContainer = true;
  networking.hostName = "proxmox";
  # The host's nftables table guards both (ansible/roles/firewall).
  networking.firewall.enable = false;
  # The host's Nix builds and switches this system (scripts/deploy-container.sh).
  nix.enable = false;
  # Port 22 is the host's sshd. Used by backup-relay and the operator.
  services.openssh.ports = [ 2222 ];
  time.timeZone = "Africa/Johannesburg";
  i18n.defaultLocale = "en_US.UTF-8";
  system.stateVersion = "26.11";
  # The journal is the host's /var/log/journal/<machine-id> (on its 68G root);
  # Vector ships it to Loki.
  services.journald.settings.Journal.SystemMaxUse = "500M";

  # The host's node exporter, Vector and iperf3 already cover the machine.
  # This one is for the container's own units (9558 is the host's).
  services.prometheus.exporters.systemd = {
    enable = true;
    port = 9559;
    extraFlags = [ "--systemd.collector.enable-restart-count" ];
  };
  systemd.services.prometheus-systemd-exporter.serviceConfig.MemoryHigh = "40M";
  systemd.services.prometheus-systemd-exporter.serviceConfig.MemoryMax = "56M";

  # The iperf3 mesh. The server on :5201 is the host's; the textfile directory
  # is bound in from the host (roles/nixos_container).
  fleet.networkTesting.enable = true;
  # network-testing's textfile dir names this group; the host's node exporter
  # reads the dir (bind-mounted), so the container only needs the group to exist.
  users.groups.node-exporter = { };

  # Quick Sync and OpenCL for Jellyfin and Immich (/dev/dri is bound in from
  # the host). The device nodes keep the Debian host's group ids, so the
  # groups here must match them or the apps can't open renderD128.
  users.groups.render.gid = lib.mkForce 104;
  users.groups.video.gid = lib.mkForce 44;

  # The container shares the host's UID/GID numbers (PrivateUsers=no). NixOS
  # gives messagebus 4, which is the host's sync user and adm group (adm reads
  # every journal). The host keeps its own accounts in 328-399 (roles/system).
  # NixOS never renumbers an existing account: edit /etc/passwd, /etc/group
  # and /var/lib/nixos/{uid,gid}-map by hand when changing these.
  users.users.messagebus.uid = lib.mkForce 980;
  users.groups.messagebus.gid = lib.mkForce 980;
  hardware.graphics = {
    enable = true;
    extraPackages = [
      pkgs.intel-media-driver
      pkgs.vpl-gpu-rt
      pkgs.intel-compute-runtime
    ];
  };

  # Nobody reads HTML manuals here, and Python 3.14.11's don't build
  # (NixOS/nixpkgs#607229).
  documentation.doc.enable = false;

  environment.systemPackages = [
    pkgs.git
    pkgs.htop
    pkgs.jq
    pkgs.python3 # scripts/router-reboot.py
    pkgs.sops
    pkgs.tailscale # CLI only; the daemon is the host's (socket bound in)
    pkgs.rsync
    pkgs.sqlite
  ];
}
