{
  host = "proxmox";
  port = 8097;
  module = "services/rustfin.nix";
  probe = {
    internal = true;
  };
}
