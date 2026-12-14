{
  host = "proxmox";
  port = 8686;
  database = "postgres:lidarr";
  module = "services/media.nix";
  # Its own login is off; access is the edge (docs/services/media-automation.md).
  edge = {
    domain = "lidarr.alexmayers.co.za";
    auth = "forward";
    levels = {
      readerPaths = [ "/signalr/*" ];
      # Settings and system; artist/album edits, searches and grabs stay editor.
      adminPaths = [
        "/api/v1/config*"
        "/api/v1/system*"
        "/api/v1/update*"
        "/api/v1/indexer*"
        "/api/v1/downloadclient*"
        "/api/v1/notification*"
        "/api/v1/importlist*"
        "/api/v1/metadata*"
        "/api/v1/rootfolder*"
        "/api/v1/remotepathmapping*"
        "/api/v1/qualityprofile*"
        "/api/v1/qualitydefinition*"
        "/api/v1/customformat*"
        "/api/v1/delayprofile*"
        "/api/v1/releaseprofile*"
        "/api/v1/metadataprofile*"
        "/api/v1/autotagging*"
      ];
    };
  };
  probe = {
    internal = true;
    public = true;
  };
}
