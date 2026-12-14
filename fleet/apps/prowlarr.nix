{
  host = "proxmox";
  port = 9696;
  database = "postgres:prowlarr";
  module = "services/media.nix";
  probe.internal = true;
}
