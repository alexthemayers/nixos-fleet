{
  host = "proxmox";
  port = 8945;
  database = "postgres:pinchflat";
  module = "services/pinchflat.nix";
  edge = {
    domain = "pinchflat.alexmayers.co.za";
    auth = "forward";
    allowedGroups = [ "pinchflat user" ];
    # Live updates over a websocket.
    flushInterval = "-1";
  };
  probe.public = true;
}
