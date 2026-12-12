{
  host = "proxmox";
  port = 8098;
  module = "services/writefreely.nix";
  edge = {
    domain = "blog.alexmayers.co.za";
    # Straight to Keycloak: WriteFreely has no auto-redirect of its own.
    redirects."/login" = "/oauth/generic";
  };
  probe.public = true;
}
