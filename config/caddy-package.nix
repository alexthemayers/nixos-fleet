{ pkgs }:
pkgs.caddy.withPlugins {
  plugins = [
    "github.com/mholt/caddy-ratelimit@v0.1.1-0.20260612195517-5625512f24f6"
  ];
  hash = "sha256-6DhAm6Nk17Vo/0EfE3We3EJ3RtcMR95/9DFHfs49hno=";
}
