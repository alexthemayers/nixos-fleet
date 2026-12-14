{
  host = "proxmox";
  port = 9925;
  module = "services/mealie.nix";
  edge = {
    domain = "mealie.alexmayers.co.za";
    # Nothing reaches Mealie without a Keycloak session in group mealie user.
    auth = "forward";
    allowedGroups = [ "mealie user" ];
  };
  probe.public = true;
}
