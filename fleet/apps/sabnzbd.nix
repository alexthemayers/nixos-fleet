{
  host = "proxmox";
  port = 8085;
  database = "none (its own history files)";
  module = "services/sabnzbd.nix";
  # No login of its own; access is the edge (docs/services/media-automation.md).
  edge = {
    domain = "sabnzbd.alexmayers.co.za";
    auth = "forward";
    # Its API reads and writes with the same GET (mode=...), so only one level.
    allowedGroups = [ "sabnzbd admin" ];
  };
  probe = {
    internal = true;
    public = true;
  };
}
