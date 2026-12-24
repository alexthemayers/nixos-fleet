# Invoices (makes PDF invoices and keeps them): our own image, from
# gitlab.alexmayers.co.za/alex.mayers/invoices, as rootless Podman under its
# own user. Database invoices in this container's Postgres (socket, peer
# auth). docs/services/invoices.md
let
  port = 8101; # the edge reaches it through compress-proxy (18101)
  uid = 2004;
in
{
  virtualisation.oci-containers.containers.invoices = {
    image = "registry.alexmayers.co.za/alex.mayers/invoices:v0.2.0@sha256:2607a29038ed5d176acb22be16a7c6ae5b28c5ab4ef02d9f8fbcad8c25ef144e";
    podman.user = "invoices";
    volumes = [ "/run/postgresql:/run/postgresql" ];
    environment = {
      # Loopback only: it believes USER_HEADER, which only the edge may set.
      HOST = "127.0.0.1";
      PORT = toString port;
      DATABASE_URL = "postgres://invoices@localhost/invoices?host=/run/postgresql";
      # Keycloak's permanent user id: whose invoices a request sees.
      USER_HEADER = "X-Auth-Request-User";
    };
    extraOptions = [
      "--network=host"
      # nspawn covers parts of /proc, which a rootless container can't mount.
      "--pid=host"
      # Peer auth: the image's uid 65532 is our invoices to Postgres.
      "--userns=keep-id:uid=65532,gid=65532"
      "--read-only"
      "--cap-drop=all"
      "--security-opt=no-new-privileges"
      # It finishes running downloads first, for at most 10 seconds.
      "--stop-timeout=15"
    ];
  };

  # Rootless: the user manager owns the container's cgroup. Start it first,
  # stop and restart with it (services/invidious.nix).
  systemd.services.podman-invoices = {
    after = [
      "postgresql.target"
      "user@${toString uid}.service"
    ];
    requires = [
      "postgresql.target"
      "user@${toString uid}.service"
    ];
  };
  # 200 invoices of 100 items, 8 at once, peaked at 198M (2026-12-23); Podman
  # and the user manager come on top.
  systemd.services."user@${toString uid}" = {
    overrideStrategy = "asDropin";
    serviceConfig.MemoryHigh = "320M";
    serviceConfig.MemoryMax = "400M";
  };

  # compress-proxy's vhost. Every tailnet peer reaches it, so it serves only
  # the edge, which asks for the login (@notEdge: services/compress-proxy.nix).
  services.caddy.virtualHosts."http://:${toString (port + 10000)}".extraConfig = ''
    respond @notEdge 403
    respond /metrics 404
  '';

  # Numbers are shared with the Proxmox host (PrivateUsers=no): 2004 and
  # 562144-627679 are unused on both sides (2003 is invidious-companion).
  users.users.invoices = {
    isSystemUser = true;
    inherit uid;
    group = "invoices";
    home = "/var/lib/invoices";
    createHome = true;
    # Keeps /run/user/2004, where rootless Podman keeps its runtime state.
    linger = true;
    subUidRanges = [
      {
        startUid = 562144;
        count = 65536;
      }
    ];
    subGidRanges = [
      {
        startGid = 562144;
        count = 65536;
      }
    ];
  };
  users.groups.invoices.gid = uid;
}
