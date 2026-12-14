{
  # oauth2-proxy's session store, beside it on the edge.
  host = "xcloud-caddy";
  port = 6379;
  database = "none";
  module = "services/redis.nix";
}
