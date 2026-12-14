{
  host = "proxmox";
  port = 3800;
  database = "postgres:invidious";
  module = "services/invidious.nix";
  edge = {
    domain = "invidious.alexmayers.co.za";
    auth = "forward";
    allowedGroups = [ "invidious user" ];
    # Video goes through the companion at /companion/: never buffered.
    flushInterval = "-1";
  };
  probe.public = true;
}
