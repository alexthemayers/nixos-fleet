# Immich and its machine learning, copied from nixpkgs (pkgs/by-name/im) so
# Immich can follow releases nixpkgs hasn't packaged yet (4.0 on 2026-12-20).
# services/immich.nix overlays these.
pkgs: rec {
  immich = pkgs.callPackage ./package.nix { inherit immich-ml; };
  immich-ml = pkgs.callPackage ./immich-ml/package.nix { inherit immich; };
}
