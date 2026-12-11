{
  # oauth2-proxy's session store, beside it on the edge.
  host = "xcloud-caddy";
  port = 6379;
  module = "services/redis.nix";
}
