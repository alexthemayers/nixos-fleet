{
  host = "xcloud-caddy";
  port = 4180;
  database = "none (sessions in Redis)";
  module = "services/oauth2-proxy.nix";
  edge = {
    domain = "auth.alexmayers.co.za";
    rateLimitZone = "auth";
    upstream = "loopback";
  };
  probe = {
    public = true;
    path = "/ping";
  };
}
