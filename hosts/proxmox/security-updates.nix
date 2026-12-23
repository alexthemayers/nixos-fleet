# Security releases that nixpkgs-unstable doesn't have yet (2026-12-23).
# Delete this file and the nixpkgs-small input once it does: Keycloak 26.8.4,
# Vaultwarden 1.38.0, Vikunja 2.9.1.
{ inputs, ... }:
{
  nixpkgs.overlays = [
    (final: prev: {
      inherit (inputs.nixpkgs-small.legacyPackages.x86_64-linux)
        keycloak
        vaultwarden
        vikunja
        ;
    })
  ];
}
