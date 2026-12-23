# What a host's services run, as a CycloneDX list for grype
# (scripts/cve-check.sh): every package a systemd unit names, and the kernel.
# Read from the config, so nothing is built and new services appear by themselves.
host:
let
  inherit (host) lib config;
  unitText =
    unit:
    toString [
      (unit.serviceConfig.ExecStart or "")
      (unit.serviceConfig.ExecStartPre or "")
      unit.script
      unit.preStart
      (map toString unit.path)
      (lib.attrValues unit.environment)
    ];
  derivations = lib.attrNames (
    builtins.getContext (toString (map unitText (lib.attrValues config.systemd.services)))
  );
  # /nix/store/<hash>-redis-8.12.2.drv
  packages = map (
    path: builtins.parseDrvName (lib.removeSuffix ".drv" (builtins.substring 44 (-1) path))
  ) derivations;

  # Where the CVE database's name isn't the package's.
  cveNames = {
    actual-server = [ "actual" ];
    bash-interactive = [ "bash" ];
    ffmpeg-headless = [ "ffmpeg" ];
    gitlab-runner = [ "gitlab_runner" ];
    grafana-loki = [ "loki" ];
    iperf = [ "iperf3" ];
    nginx = [
      "nginx"
      "nginx_open_source"
    ];
    nodejs = [ "node.js" ];
    oauth2-proxy = [ "oauth2_proxy" ];
    "perl${host.pkgs.perl.version}-Image-ExifTool" = [ "exiftool" ];
    python3 = [ "python" ];
    qbittorrent-nox = [ "qbittorrent" ];
    qemu-host-cpu-only = [ "qemu" ];
  };
  component = version: cpe: name: {
    type = "application";
    inherit name version;
    cpe = "cpe:2.3:${cpe}:${name}:${version}:*:*:*:*:*:*:*";
  };
  # The container uses the Proxmox host's kernel, which isn't in this flake.
  kernel = lib.optional (!config.boot.isContainer) (
    component config.boot.kernelPackages.kernel.version "o:linux" "linux_kernel"
  );
in
{
  bomFormat = "CycloneDX";
  specVersion = "1.5";
  components =
    kernel
    ++ lib.unique (
      lib.concatMap (p: map (component p.version "a:*") (cveNames.${p.name} or [ p.name ])) (
        lib.filter (p: p.version != "") packages
      )
    );
}
