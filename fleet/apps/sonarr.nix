{
  host = "proxmox";
  port = 8989;
  database = "postgres:sonarr";
  module = "services/media.nix";
  # Its own login is off; access is the edge (docs/services/media-automation.md).
  edge = {
    domain = "sonarr.alexmayers.co.za";
    auth = "forward";
    levels = {
      readerPaths = [ "/signalr/*" ];
      # Settings and system; series/movie edits, searches and grabs stay editor.
      adminPaths = [
        "/api/v3/config*"
        "/api/v3/system*"
        "/api/v3/update*"
        "/api/v3/indexer*"
        "/api/v3/downloadclient*"
        "/api/v3/notification*"
        "/api/v3/importlist*"
        "/api/v3/metadata*"
        "/api/v3/rootfolder*"
        "/api/v3/remotepathmapping*"
        "/api/v3/qualityprofile*"
        "/api/v3/qualitydefinition*"
        "/api/v3/customformat*"
        "/api/v3/delayprofile*"
        "/api/v3/releaseprofile*"
        "/api/v3/autotagging*"
      ];
    };
  };
  probe = {
    internal = true;
    public = true;
  };
}
