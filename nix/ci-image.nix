# The CI job's image (.gitlab-ci.yml): Nix, what `make ci` runs, the
# formatter and every flake input, with a Nix database so they are valid
# store paths. Its registry tag is a hash of this file and flake.lock
# (scripts/ci-image.sh): change either and the next pipeline builds and
# pushes a new one. A job then downloads nothing and fetches no input.
{ pkgs, inputs }:
let
  inherit (pkgs) lib;
  tools = [
    pkgs.ansible
    pkgs.ansible-lint
    pkgs.bash
    pkgs.coreutils
    pkgs.curl
    pkgs.findutils
    pkgs.git
    pkgs.gnugrep
    pkgs.gnumake
    pkgs.gnused
    pkgs.gnutar
    pkgs.grype # scripts/cve-check.sh
    pkgs.gzip
    pkgs.jq
    pkgs.nix
    pkgs.nixfmt-tree # flake.nix's formatter: nix fmt
    pkgs.shellcheck
  ];
  # Every input's source, nested ones too (deploy-rs brings its own nixpkgs):
  # nix flake check finds them in the store rather than unpacking them, which
  # took ~100s a job.
  sources = input: [ input.outPath ] ++ lib.concatMap sources (lib.attrValues (input.inputs or { }));
  inputPaths = lib.unique (lib.concatMap sources (lib.attrValues (removeAttrs inputs [ "self" ])));
  # Listed in a file: in the image, not linked into /.
  flakeInputs = pkgs.writeTextDir "etc/ci-flake-inputs" (lib.concatStringsSep "\n" inputPaths + "\n");
  # Root in a container: no nixbld users, no sandbox.
  nixConf = pkgs.writeTextDir "etc/nix/nix.conf" ''
    experimental-features = nix-command flakes
    sandbox = false
    build-users-group =
  '';
  certs = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
in
pkgs.dockerTools.streamLayeredImage {
  name = "ci";
  contents = tools ++ [
    flakeInputs
    nixConf
    pkgs.dockerTools.binSh
    pkgs.dockerTools.caCertificates
    pkgs.dockerTools.fakeNss
    pkgs.dockerTools.usrBinEnv
  ];
  includeNixDB = true;
  extraCommands = ''
    mkdir -p -m 1777 tmp
    mkdir -p root
  '';
  config.Env = [
    "PATH=/bin"
    "USER=root"
    "HOME=/root"
    "SSL_CERT_FILE=${certs}"
    "NIX_SSL_CERT_FILE=${certs}"
  ];
}
