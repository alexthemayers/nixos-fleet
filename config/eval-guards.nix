{
  config,
  lib,
  ...
}:
let
  # Walk hosts/<name>/**/*.nix. Path flake eval (rsync without .git) still
  # sees these files; a git flake only sees tracked ones.
  hostsRoot = ../hosts;
  hostDirs = lib.filterAttrs (_: t: t == "directory") (builtins.readDir hostsRoot);
  nixFilesIn =
    dir:
    let
      entries = builtins.readDir dir;
    in
    lib.concatLists (
      lib.mapAttrsToList (
        n: t:
        if t == "regular" && lib.hasSuffix ".nix" n then
          [ (dir + "/${n}") ]
        else if t == "directory" then
          nixFilesIn (dir + "/${n}")
        else
          [ ]
      ) entries
    );
  hostNix = lib.concatMap (name: nixFilesIn (hostsRoot + "/${name}")) (lib.attrNames hostDirs);
  # Application enablement belongs in fleet/apps and the service module.
  # Host files stay hostname, hardware, disk, and hub RAM caps.
  forbidden = [
    "fleet.apps"
    "fleet.services"
    "virtualHosts"
  ];
  hostFileHits = lib.concatMap (
    path:
    let
      text = builtins.readFile path;
      hits = lib.filter (p: lib.hasInfix p text) forbidden;
    in
    map (p: "${toString path}: ${p}") hits
  ) hostNix;

  substituterUrls =
    (config.nix.settings.substituters or [ ]) ++ (config.nix.settings.extra-substituters or [ ]);
  atticCache = lib.filter (u: lib.hasInfix "attic" u) substituterUrls;
in
{
  assertions = [
    {
      assertion = hostFileHits == [ ];
      message = ''
        hosts/ must not enable applications. Put host, port, and vhost in
        fleet/apps and the service module (docs/decisions.md):
        ${lib.concatStringsSep "\n" hostFileHits}
      '';
    }
    {
      assertion = atticCache == [ ];
      message = ''
        Deployed hosts must not list Attic in nix.settings.substituters
        or extra-substituters (docs/decisions.md).
        Found: ${lib.concatStringsSep ", " atticCache}
      '';
    }
    {
      # A switch that restarts tailscaled leaves the restarted exporter with
      # no MagicDNS; it exits 1 and deploy-rs rolls the host back.
      assertion =
        !config.services.prometheus.exporters.smokeping.enable
        || config.systemd.services.prometheus-smokeping-exporter.restartIfChanged == false;
      message = ''
        prometheus-smokeping-exporter must set restartIfChanged = false
        (config/observability.nix). Restarting it during a switch that
        restarts tailscaled made deploy-rs roll xcloud-caddy back on
        2026-11-08.
      '';
    }
    {
      # A timer without Persistent loses its last-trigger stamp on reboot, so
      # BackupTimerStale reads 0 and pages on a healthy backup.
      assertion =
        !config.services.postgresqlBackup.enable
        || (config.systemd.timers.postgresqlBackup.timerConfig.Persistent or false) == true;
      message = ''
        systemd.timers.postgresqlBackup must set Persistent = true
        (services/postgres.nix). Without it a reboot made BackupTimerStale
        fire on a healthy backup on 2026-11-08.
      '';
    }
    {
      assertion =
        !config.services.gitlab.enable
        || (config.systemd.timers.gitlab-backup.timerConfig.Persistent or false) == true;
      message = ''
        systemd.timers.gitlab-backup must set Persistent = true
        (services/gitlab.nix). Without it every reboot made BackupTimerStale
        fire on a healthy backup until the next 03:00 run (2026-12-07).
      '';
    }
  ];
}
