# Hermes Agent (Nous Research): one rootless Podman container as the hermes
# user. Its shell commands run in that container (terminal.backend local).
# The host drops its traffic to private and tailnet addresses
# (roles/firewall). docs/services/hermes.md
{ config, pkgs, ... }:
let
  # Nix owns config.yaml: it is copied in on every start, so edits made in
  # the dashboard last until the next restart.
  configFile = (pkgs.formats.yaml { }).generate "hermes-config.yaml" {
    model = {
      provider = "anthropic";
      default = "claude-haiku-5-5";
    };
    terminal.backend = "local";
    approvals.deny = [
      "sudo *"
      "su *"
      "podman *"
      "docker *"
    ];
    security.allow_private_urls = false;
    dashboard = {
      public_url = "https://hermes.alexmayers.co.za";
      # xcloud-caddy's tailnet addresses, and the compressing proxy in
      # front of every app (services/compress-proxy.nix).
      trusted_proxies = [
        "127.0.0.1"
        "100.119.94.2"
        "fd7a:115c:a1e0::f936:5e02"
      ];
      # Keycloak public client `hermes` (PKCE). The `hermes` group is
      # enforced by oauth2-proxy at the edge; Hermes can't check groups.
      oauth = {
        provider = "self-hosted";
        self_hosted = {
          issuer = "https://identity.alexmayers.co.za/realms/master";
          client_id = "hermes";
        };
      };
    };
  };
in
{
  sops.secrets."hermes/env" = {
    owner = "hermes";
    restartUnits = [ "podman-hermes.service" ];
  };

  virtualisation.podman.enable = true;
  # Inside nspawn: the session keyring (keyctl) is blocked and /proc/sys is
  # read-only, so crun can't create a keyring or set ping_group_range.
  virtualisation.containers.containersConf.settings.containers = {
    keyring = false;
    default_sysctls = [ ];
  };

  virtualisation.oci-containers.backend = "podman";
  virtualisation.oci-containers.containers.hermes = {
    image = "docker.io/nousresearch/hermes-agent:v1.0.7@sha256:23c880e74ba785f7a6a39455a712bf2a1d4c798d63aa29034919a1464383c68f";
    podman.user = "hermes";
    ports = [ "9119:9119" ];
    volumes = [ "/var/lib/hermes/data:/opt/data" ];
    # With --pid=host the entrypoint isn't PID 1, so the image skips its s6
    # supervisor (and HERMES_DASHBOARD): the dashboard is the one process.
    # Its Chat tab runs in an on-demand gateway with no bots or scheduled jobs
    # (v1.0 dashboard.sessions default). --skip-build: the
    # image ships the web UI built and has no pnpm to rebuild it.
    cmd = [
      "dashboard"
      "--host"
      "0.0.0.0"
      "--port"
      "9119"
      "--no-open"
      "--skip-build"
    ];
    environmentFiles = [ config.sops.secrets."hermes/env".path ]; # ANTHROPIC_API_KEY
    extraOptions = [
      # A rootless container can't mount its own /proc under nspawn, which
      # covers parts of it; with the container's PID namespace it binds that.
      # Hermes sees the container's process list, not their memory.
      "--pid=host"
      # The image's hermes user (10000) is our hermes (2000) on disk.
      "--userns=keep-id:uid=10000,gid=10000"
      "--memory=6g"
    ];
  };

  systemd.services.podman-hermes = {
    preStart = ''
      install -d -m 700 /var/lib/hermes/data
      install -m 600 ${configFile} /var/lib/hermes/data/config.yaml
    '';
    # The dashboard has no init (--pid=host) and dies on SIGTERM: podman
    # exits 143 on every clean stop.
    serviceConfig.SuccessExitStatus = [ 143 ];
    # Rootless: hermes's user manager owns the container's cgroup. Stop
    # before it at shutdown, or it kills the container under podman. Without
    # it podman fails every 5 s until someone starts it (Invidious, 2026-12-21).
    after = [ "user@2000.service" ];
    requires = [ "user@2000.service" ];
  };

  # Numbers are shared with the Proxmox host (PrivateUsers=no): 2000 and
  # 300000-365535 are unused on both sides. roles/firewall matches uid 2000.
  users.users.hermes = {
    isSystemUser = true;
    uid = 2000;
    group = "hermes";
    home = "/var/lib/hermes";
    createHome = true;
    linger = true;
    subUidRanges = [
      {
        startUid = 300000;
        count = 65536;
      }
    ];
    subGidRanges = [
      {
        startGid = 300000;
        count = 65536;
      }
    ];
  };
  users.groups.hermes.gid = 2000;
}
