{
  description = "Unified flake for nixos-fleet";
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    # Only for Grafana 13.3.2 (services/observability.nix). Drop it once
    # nixpkgs-unstable has 13.3.2.
    nixpkgs-master.url = "github:NixOS/nixpkgs/master";
    deploy-rs.url = "github:serokell/deploy-rs";
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      disko,
      deploy-rs,
      sops-nix,
      ...
    }:
    let
      # aarch64-darwin: laptop formatter and devShell. No aarch64-linux
      # NixOS hosts (rpi4 decommissioned).
      systems = [
        "x86_64-linux"
        "aarch64-darwin"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      # Host keys are pinned in ssh/fleet_known_hosts and installed as the
      # global known_hosts (config/basics.nix), so deploys verify them.
      # -A is deliberately absent: nothing in an activation needs the operator's
      # SSH agent, and forwarding it to every deploy target is a needless risk.
      fleetSshOpts = [
        "-o"
        "StrictHostKeyChecking=yes"
        "-o"
        "ControlMaster=auto"
        "-o"
        "ControlPath=~/.ssh/deploy-%C"
        "-o"
        "ControlPersist=10m"
      ];

      # remoteBuild = true makes the *target* evaluate and build its own closure.
      # On the 1 GiB postgres VM that OOM-killed nix-daemon, so every node
      # builds on the deployer instead. Deploy-host.sh sets remoteBuild =
      # false for the cloud VMs for the same reason.
      # fastConnection = true: nix copy from this builder store. The target
      # does not fetch NARs during the copy. Host nix.conf still lists
      # cache.nixos.org for everything else.
      mkNode =
        {
          hostname,
          system ? "x86_64-linux",
          remoteBuild ? true,
          magicRollback ? true,
        }:
        {
          inherit hostname remoteBuild magicRollback;
          fastConnection = true;
          sshOpts = fleetSshOpts;
          profiles.system = {
            sshUser = "root";
            path = deploy-rs.lib.${system}.activate.nixos self.nixosConfigurations.${hostname};
          };
        };

      commonModules = [
        sops-nix.nixosModules.sops
        ./config/secrets.nix
        ./config/basics.nix
        ./config/security.nix
        ./config/system.nix
        ./config/users.nix
        ./config/observability.nix
        ./services/tailscale.nix
      ];

      mkSystem =
        modules:
        nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = {
            inherit inputs;
          };
          inherit modules;
        };

      # Reads fleet/apps/*.nix (not config.fleet.apps) so heavy modules are
      # only imported on the host that runs them.
      fleetAppModules = import ./config/fleet-app-imports.nix nixpkgs.lib;
    in
    {
      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);
      packages = forAllSystems (
        pkgs:
        nixpkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux (import ./packages/gitlab pkgs)
        // {
          # Tools the GitLab CI job adds on top of the nixos/nix image.
          ci-tools = pkgs.symlinkJoin {
            name = "ci-tools";
            paths = [
              pkgs.ansible
              pkgs.ansible-lint
              pkgs.bash
              pkgs.coreutils
              pkgs.findutils
              pkgs.git
              pkgs.gnugrep
              pkgs.gnumake
              pkgs.gnused
              pkgs.shellcheck
            ];
          };
        }
      );
      devShells = forAllSystems (pkgs: {
        # scripts/update-gitlab.py (make update-gitlab).
        gitlab-update = pkgs.mkShell {
          packages = [
            (pkgs.python3.withPackages (p: [
              p.packaging
              p.requests
            ]))
            pkgs.bundix
            pkgs.bundler
            pkgs.curl
            pkgs.gnumake
            pkgs.gnutar
            pkgs.bzip2
            pkgs.nurl
            pkgs.prefetch-yarn-deps
          ];
        };
        # `nix develop -c make ci` runs every CI gate locally.
        default = pkgs.mkShell {
          buildInputs = [
            deploy-rs.packages.${pkgs.stdenv.hostPlatform.system}.deploy-rs
            pkgs.git
            pkgs.openssh
            pkgs.gnumake
            pkgs.ansible
            pkgs.ansible-lint
            pkgs.shellcheck
          ];
        };
      });
      checks = nixpkgs.lib.genAttrs [ "x86_64-linux" ] (
        system:
        let
          nodesForSystem = nixpkgs.lib.filterAttrs (
            name: node: self.nixosConfigurations.${name}.pkgs.stdenv.hostPlatform.system == system
          ) self.deploy.nodes;
        in
        deploy-rs.lib.${system}.deployChecks { nodes = nodesForSystem; }
      );
      nixosConfigurations = {
        xcloud-postgres = mkSystem (
          commonModules
          ++ [
            disko.nixosModules.disko
            ./config/xcloud-vm.nix
            ./hosts/xcloud-postgres/disk-config.nix
            ./hosts/xcloud-postgres/configuration.nix
            ./services/postgres.nix
          ]
          ++ fleetAppModules "xcloud-postgres"
        );

        xcloud-caddy = mkSystem (
          commonModules
          ++ [
            disko.nixosModules.disko
            ./disko/disk-config.nix
            ./config/xcloud-vm.nix
            ./hosts/xcloud-caddy/configuration.nix
          ]
          ++ fleetAppModules "xcloud-caddy"
        );

        # The NixOS container on the Proxmox host. Not a deploy-rs node:
        # scripts/deploy-container.sh builds and switches it on the host.
        proxmox = mkSystem (
          [
            sops-nix.nixosModules.sops
            ./config/secrets.nix
            ./config/basics.nix
            ./config/users.nix
            ./config/network-testing.nix
            ./hosts/proxmox/default.nix
            ./services/backup-relay.nix
            ./services/state-backup.nix
            ./services/unit-memory-throttle.nix
            ./services/media-telemetry.nix
            ./services/gitlab-runner.nix
          ]
          ++ fleetAppModules "proxmox"
        );
        gaming = mkSystem (
          commonModules
          ++ [
            disko.nixosModules.disko
            ./disko/disk-config.nix
            ./hosts/gaming/configuration.nix
            ./hosts/gaming/desktop.nix
            ./hosts/gaming/gaming.nix
            ./hosts/gaming/amdgpu.nix
            ./hosts/gaming/bluetooth.nix
            ./hosts/gaming/alex.nix
            ./programs/ut2004.nix
          ]
        );
      };

      deploy.nodes = {
        xcloud-caddy = mkNode {
          hostname = "xcloud-caddy";
          remoteBuild = false;
        };
        xcloud-postgres = mkNode {
          hostname = "xcloud-postgres";
          remoteBuild = false;
        };
        gaming = mkNode {
          hostname = "gaming";
          remoteBuild = false;
        };
      };
    };
}
