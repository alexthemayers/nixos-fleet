{
  config,
  lib,
  ...
}:
let
  cfg = config.fleet.inventory;
  hostname = config.networking.hostName;
in
{
  options.fleet.inventory = {
    hosts = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "Every machine the fleet addresses by name, NixOS or not.";
    };

    nixosHosts = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "Hosts built and deployed from this flake.";
    };

    nodes = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            tailscalePort = lib.mkOption {
              type = lib.types.port;
              description = "Unique WireGuard port for this host's tailscaled.";
            };
          };
        }
      );
      description = "Per-host network identity. Adding a NixOS host means adding an entry here.";
    };
  };

  config = {
    fleet.inventory = {
      nixosHosts = [
        "xcloud-caddy"
        "xcloud-postgres"
        "gaming"
      ];

      hosts = cfg.nixosHosts ++ [
        # Not NixOS, load-bearing anyway.
        "proxmox" # the hypervisor, configured from ansible/
        "truenas-scale" # NFS for nearly all file state
        "m3pro" # workstation, scraped on purpose
        "proxmox-applications-debian" # VM 109; collection fleet.debian_guest
        "proxmox-gitlab-debian" # VM 110; GitLab
        "proxmox-observability-debian" # VM 111; metrics, logs, Grafana, ntfy
        "proxmox-dev" # MagicDNS name of VM 112, the Debian builder
      ];

      nodes = {
        gaming = {
          tailscalePort = 41642;
        };
        xcloud-caddy = {
          tailscalePort = 41642;
        };
        xcloud-postgres = {
          tailscalePort = 41642;
        };
      };
    };

    services.tailscale.port = lib.mkIf (cfg.nodes ? ${hostname}) (
      lib.mkForce cfg.nodes.${hostname}.tailscalePort
    );

    assertions =
      let
        missingNodes = lib.filter (h: !(cfg.nodes ? ${h})) cfg.nixosHosts;
      in
      [
        {
          assertion = missingNodes == [ ];
          message = ''
            fleet.inventory.nixosHosts without a fleet.inventory.nodes entry:
            ${lib.concatStringsSep ", " missingNodes}
          '';
        }
      ];
  };
}
