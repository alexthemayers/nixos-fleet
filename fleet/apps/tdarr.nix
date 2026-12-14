{
  host = "proxmox";
  port = 8265;
  database = "none (its own JSON database)";
  module = "services/media.nix";
  # Its own login is off; access is the edge (docs/services/media-automation.md).
  edge = {
    domain = "tdarr.alexmayers.co.za";
    auth = "forward";
    # Its UI reads and writes with the same POST, so only one level.
    allowedGroups = [ "tdarr admin" ];
  };
  probe = {
    internal = true;
    public = true;
  };
}
