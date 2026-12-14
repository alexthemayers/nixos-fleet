{
  host = "proxmox";
  port = 8080;
  database = "postgres:gitlab";
  module = "services/gitlab.nix";
  dashboard = "Apps/gitlab.json";
  edge = {
    domain = "gitlab.alexmayers.co.za";
    rateLimit = "heavy";
  };
  probe = {
    public = true;
    path = "/users/sign_in";
  };
}
