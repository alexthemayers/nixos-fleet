{
  host = "proxmox";
  port = 8081;
  database = "none (its own state files)";
  module = "services/media.nix";
  probe.internal = true;
}
