{
  host = "proxmox";
  port = 8085;
  database = "none (its own history files)";
  module = "services/sabnzbd.nix";
  probe.internal = true;
}
