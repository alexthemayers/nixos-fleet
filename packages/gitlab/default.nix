# GitLab, Gitaly, gitlab-shell and Workhorse, copied from nixpkgs
# (pkgs/by-name/gi) so GitLab can follow every release on the day it ships.
# Bump with `make update-gitlab`; services/gitlab.nix overlays these.
pkgs:
let
  # yarn-berry-fetcher 1.3.3 keeps a read-only file at 0444 in its zip where
  # Yarn writes 0644, so GitLab 19.7's highlightjs-4d fails its checksum.
  # Real Yarn 4.19 reproduces the lockfile's checksum; this patch does too.
  gitlab-yarn-berry-fetcher = pkgs.yarn-berry_4.yarn-berry-fetcher.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./yarn-berry-fetcher-modes.patch ];
  });
in
{
  inherit gitlab-yarn-berry-fetcher;
  gitlab = pkgs.callPackage ./gitlab/package.nix { inherit gitlab-yarn-berry-fetcher; };
  gitlab-workhorse = pkgs.callPackage ./gitlab/gitlab-workhorse { };
  gitaly = pkgs.callPackage ./gitaly/package.nix { };
  gitlab-shell = pkgs.callPackage ./gitlab-shell/package.nix { };
}
