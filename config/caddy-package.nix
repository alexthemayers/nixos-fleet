{ pkgs }:
pkgs.caddy.withPlugins {
  plugins = [
    "github.com/corazawaf/coraza-caddy/v2@v2.6.2"
    "github.com/mholt/caddy-l4@v0.1.1"
    "github.com/mholt/caddy-ratelimit@v0.1.1-0.20260612195517-5625512f24f6"
  ];
  hash = "sha256-Fxbc3jAhlH0LbIFV4qap++YeB0LtT8KLtBLOwzlL2Wo=";
}
