{
  host = "proxmox";
  port = 5010;
  database = "none (blobs on disk)";
  module = "services/registry-cache.nix";
  dashboard = "Apps/gitlab.json";
  probe.internal = true;
}
