# WriteFreely (blog), one blog at the root (single user). SQLite and keys in
# /var/lib/writefreely. Login is Keycloak only. docs/services/apps.md
{ config, lib, ... }:
let
  secret = config.sops.secrets."writefreely/client_secret".path;
in
{
  sops.secrets."writefreely/client_secret".owner = "writefreely";
  sops.secrets."writefreely/admin_password".owner = "writefreely";

  services.writefreely = {
    enable = true;
    host = "blog.alexmayers.co.za";
    admin.name = "alex";
    admin.initialPasswordFile = config.sops.secrets."writefreely/admin_password".path;
    settings = {
      app = {
        host = "https://blog.alexmayers.co.za";
        site_name = "Alex Mayers";
        single_user = true;
        open_registration = false;
        disable_password_auth = true;
        federation = false;
        update_checks = false;
      };
      server.port = 8098;
      "oauth.generic" = {
        client_id = "writefreely";
        client_secret = "#oidcsecret#";
        host = "https://identity.alexmayers.co.za";
        display_name = "Keycloak";
        auth_endpoint = "/realms/master/protocol/openid-connect/auth";
        token_endpoint = "/realms/master/protocol/openid-connect/token";
        inspect_endpoint = "/realms/master/protocol/openid-connect/userinfo";
        scope = "openid profile email";
        map_user_id = "sub";
        map_username = "preferred_username";
        map_display_name = "name";
        map_email = "email";
      };
    };
  };

  # The module copies config.ini from the store; the client secret goes in
  # afterwards (shell built-ins only, so it is in no process's argv), and
  # never reaches the store.
  systemd.services.writefreely.preStart = lib.mkAfter ''
    umask 077
    s=$(<${secret})
    c=$(</var/lib/writefreely/config.ini)
    printf '%s\n' "''${c//'#oidcsecret#'/$s}" > /var/lib/writefreely/config.ini.new
    mv /var/lib/writefreely/config.ini.new /var/lib/writefreely/config.ini
  '';
  systemd.services.writefreely.serviceConfig = {
    MemoryHigh = "64M";
    MemoryMax = "96M";
  };
}
