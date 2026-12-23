# GitLab CI runner for every project (an instance runner): Docker-executor
# jobs in rootless Podman, one at a time, as the gitlab-runner user. podman-ci
# serves the Docker API on that user's socket. docs/services/gitlab-runner.md
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Shared with the Proxmox host (PrivateUsers=no): free on both sides, and
  # the subuid range follows Hermes's 300000-365535.
  uid = 2001;
  runtimeDir = "/run/user/${toString uid}";
  cacheDir = "/var/lib/gitlab-runner-cache";
  socket = "${runtimeDir}/podman/podman.sock";
  # Only for CI. Under nspawn a rootless container can't mount its own /proc
  # (pidns host, as Hermes's --pid=host), create a keyring or set sysctls.
  # cgroupfs: the API service is a system unit with no user D-Bus. Podman
  # then runs jobs without a cgroup of their own, in podman-ci's. netns pasta:
  # the default bridge needs netavark to set ip_forward, and /proc/sys is
  # read-only; the runner's volume-permission container ignores network_mode.
  containersConf = pkgs.writeText "gitlab-runner-containers.conf" ''
    [containers]
    pidns = "host"
    netns = "pasta"
    keyring = false
    default_sysctls = []

    [engine]
    cgroup_manager = "cgroupfs"
    events_logger = "file"
  '';
in
{
  # CI_SERVER_URL (http://gitlab.ci.internal:8080) and CI_SERVER_TOKEN
  # (glrt-…): instance runner 5, made in GitLab's Admin area, CI/CD, Runners.
  sops.secrets."gitlab-runner/env" = {
    owner = "gitlab-runner";
    restartUnits = [ "gitlab-runner.service" ];
  };

  users.users.gitlab-runner = {
    isSystemUser = true;
    inherit uid;
    group = "gitlab-runner";
    home = "/var/lib/gitlab-runner";
    createHome = true;
    # Keeps /run/user/2001, where rootless Podman keeps its runtime state.
    linger = true;
    subUidRanges = [
      {
        startUid = 365536;
        count = 65536;
      }
    ];
    subGidRanges = [
      {
        startGid = 365536;
        count = 65536;
      }
    ];
  };
  users.groups.gitlab-runner.gid = uid;

  systemd.services.podman-ci = {
    description = "Podman API for GitLab CI jobs (rootless)";
    wantedBy = [ "multi-user.target" ];
    requires = [ "user-runtime-dir@${toString uid}.service" ];
    after = [ "user-runtime-dir@${toString uid}.service" ];
    # Without the bind the images would fill the container's root volume.
    unitConfig.AssertPathIsMountPoint = "/var/lib/gitlab-runner";
    # newuidmap/newgidmap are setuid wrappers.
    path = [
      "/run/wrappers"
      pkgs.podman
    ];
    environment = {
      XDG_RUNTIME_DIR = runtimeDir;
      CONTAINERS_CONF_OVERRIDE = "${containersConf}";
    };
    serviceConfig = {
      User = "gitlab-runner";
      Group = "gitlab-runner";
      ExecStart = "${pkgs.podman}/bin/podman system service --time=0 unix://${socket}";
      Delegate = true;
      Restart = "always";
      # Every job runs in this cgroup (crun can't make one per job here), so
      # this is the job's limit too: one at a time. make ci peaked at 7.37G
      # (page cache included), 75% of MemoryHigh (docs/decisions.md).
      MemoryHigh = "10368M";
      MemoryMax = "13056M";
    };
  };

  # Every flake.lock change leaves another CI image behind. Goes through the
  # API, so images of a running job are kept; the next job pulls what it needs.
  systemd.services.podman-ci-prune = {
    description = "Remove unused GitLab CI images";
    startAt = "Sun 06:00";
    requires = [ "podman-ci.service" ];
    after = [ "podman-ci.service" ];
    serviceConfig = {
      Type = "oneshot";
      User = "gitlab-runner";
      ExecStart = "${pkgs.podman}/bin/podman --url unix://${socket} image prune --all --force";
    };
  };

  # The module turns on rootful Docker for a docker executor (mkDefault): the
  # executor talks to podman-ci instead, and Docker fails under nspawn anyway.
  virtualisation.docker.enable = false;

  # One name for GitLab from both sides. The runner hands its URL to the
  # helper container that uploads artifacts, where 127.0.0.1 is the
  # container's own: here the name is loopback; in a job container
  # dockerExtraHosts (listed first in its /etc/hosts) makes it 169.254.1.2,
  # pasta's address for this container.
  networking.hosts."127.0.0.1" = [ "gitlab.ci.internal" ];

  services.gitlab-runner = {
    enable = true;
    settings = {
      concurrent = 1;
      listen_address = "127.0.0.1:9252";
    };
    services.fleet = {
      authenticationTokenConfigFile = config.sops.secrets."gitlab-runner/env".path;
      executor = "docker";
      # For a job without image:; .gitlab-ci.yml names the same one.
      dockerImage = "docker.io/nixos/nix:2.35.6";
      limit = 1;
      dockerExtraHosts = [ "gitlab.ci.internal:169.254.1.2" ];
      # Jobs clone over the public URL.
      cloneUrl = "https://gitlab.alexmayers.co.za";
      # No network_mode: netns in containersConf gives every container pasta,
      # and with network_mode set the runner also attaches the job to that
      # network, which Podman refuses outside bridge mode.
      # Jobs' cache: blocks (rustfin's cargo trees) live per project under
      # this directory, the ssd/gitlab-runner-cache dataset bound in.
      registrationFlags = [
        "--docker-host"
        "unix://${socket}"
        "--docker-cache-dir"
        cacheDir
      ];
    };
  };
  systemd.tmpfiles.rules = [ "d ${cacheDir} 0700 gitlab-runner gitlab-runner -" ];

  systemd.services.gitlab-runner = {
    unitConfig.RequiresMountsFor = [ cacheDir ];
    requires = [ "podman-ci.service" ];
    # Stop before GitLab: an aborted job's trace goes to nginx/workhorse, and
    # with them gone the runner retries until its shutdown timeout and fails.
    after = [
      "podman-ci.service"
      "nginx.service"
      "gitlab-workhorse.service"
      "gitlab.service"
    ];
    serviceConfig = {
      Restart = "on-failure";
      DynamicUser = lib.mkForce false;
      User = "gitlab-runner";
      Group = "gitlab-runner";
      # config.toml holds the runner token; StateDirectory defaults to 0755.
      StateDirectoryMode = "0700";
      MemoryHigh = "144M";
      MemoryMax = "192M";
    };
  };
}
