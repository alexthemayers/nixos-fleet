# GitLab, Gitaly, gitlab-shell and Workhorse, copied from nixpkgs
# (pkgs/by-name/gi) so GitLab can follow every release on the day it ships.
# Bump with `make update-gitlab`; services/gitlab.nix overlays these.
pkgs: {
  gitlab = pkgs.callPackage ./gitlab/package.nix { };
  gitlab-workhorse = pkgs.callPackage ./gitlab/gitlab-workhorse { };
  gitaly = pkgs.callPackage ./gitaly/package.nix { };
  gitlab-shell = pkgs.callPackage ./gitlab-shell/package.nix { };
}
