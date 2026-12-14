{
  host = "proxmox";
  port = 6767;
  database = "postgres:bazarr";
  module = "services/media.nix";
  # Its own login is off; access is the edge (docs/services/media-automation.md).
  edge = {
    domain = "bazarr.alexmayers.co.za";
    auth = "forward";
    levels = {
      readerPaths = [ "/api/socket.io/*" ];
      # Settings, backups, tasks, restart; subtitle searches stay editor.
      adminPaths = [ "/api/system*" ];
    };
  };
  probe = {
    internal = true;
    public = true;
  };
}
