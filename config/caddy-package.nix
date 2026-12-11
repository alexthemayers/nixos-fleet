{ pkgs }:
pkgs.caddy.withPlugins {
  plugins = [
    "github.com/mholt/caddy-ratelimit@v0.1.1-0.20260612195517-5625512f24f6"
  ];
  hash = "sha256-mfY+ldXq435FoilK6fdnwk7IXWvfNi74VRAs0FtCoAE=";
}
