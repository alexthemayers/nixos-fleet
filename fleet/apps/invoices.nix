{
  host = "proxmox";
  port = 8101;
  database = "postgres:invoices";
  module = "services/invoices.nix";
  unit = "podman-invoices";
  dashboard = "Apps/small-apps.json";
  edge = {
    domain = "invoices.alexmayers.co.za";
    # It has no login: it believes the identity headers of the edge.
    auth = "forward";
    allowedGroups = [ "invoices user" ];
    # It sends a stricter Content-Security-Policy of its own; the default set
    # would replace it.
    securityHeaders = "loose";
  };
  probe = {
    public = true;
    path = "/healthz";
  };
}
