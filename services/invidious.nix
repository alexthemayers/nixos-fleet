# Invidious (a YouTube front end) from nixpkgs, and upstream's companion
# image, which plays the videos, as rootless Podman under its own user.
# Database invidious in this container's Postgres (the module's
# createLocally: socket, peer auth). docs/services/invidious.md
{ config, pkgs, ... }:
let
  port = 3800; # the edge reaches it through compress-proxy (13800)
  companionPort = 8282;
  companionHome = "/var/lib/invidious-companion";
  uid = 2003;
in
{
  services.invidious = {
    enable = true;
    # The companion's player response has no "storyboards" key, and the
    # fallback is a String, so /api/v1/videos returns an empty 200 and no
    # video plays (iv-org/invidious#6018, open, fix not released). Drop
    # when nixpkgs' Invidious has it: --replace-fail then fails the build.
    package = pkgs.invidious.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace src/invidious/videos/videos.cr --replace-fail \
          'info.dig?("storyboards") || JSON::Any.new("{}")' \
          'info.dig?("storyboards") || JSON::Any.new({} of String => JSON::Any)'
      '';
    });
    inherit port;
    address = "127.0.0.1";
    domain = "invidious.alexmayers.co.za";
    database.createLocally = true;
    settings = {
      https_only = true;
      external_port = 443;
      # Only group invidious user reaches it (the edge); accounts keep
      # subscriptions and history.
      registration_enabled = true;
      statistics_enabled = false;
      use_pubsub_feeds = false;
      invidious_companion = [
        { private_url = "http://127.0.0.1:${toString companionPort}/companion"; }
      ];
    };
    # The shared companion key, as {"invidious_companion_key": ...}.
    extraSettingsFile = "/run/credentials/invidious.service/companion.json";
  };

  # The companion key never leaves this container and needs no restore, so
  # it is made here at first start (like the module's own hmac_key), not
  # kept in sops. Both sides read it from this directory.
  systemd.services.invidious-companion-key = {
    description = "Make the Invidious companion key";
    path = [ pkgs.coreutils ];
    serviceConfig.Type = "oneshot";
    serviceConfig.RemainAfterExit = true;
    script = ''
      umask 077
      install -d -m 750 -o invidious-companion -g invidious-companion ${companionHome}
      if [ ! -s ${companionHome}/key.env ]; then
        key=$(tr -dc A-Za-z0-9 </dev/urandom | head -c 16)
        printf 'SERVER_SECRET_KEY=%s\n' "$key" >${companionHome}/key.env
        printf '{"invidious_companion_key":"%s"}\n' "$key" >${companionHome}/invidious.json
        chown invidious-companion: ${companionHome}/key.env
      fi
    '';
  };

  systemd.services.invidious = {
    after = [ "invidious-companion-key.service" ];
    requires = [ "invidious-companion-key.service" ];
    serviceConfig.LoadCredential = [ "companion.json:${companionHome}/invidious.json" ];
    serviceConfig.MemoryHigh = "384M";
    serviceConfig.MemoryMax = "512M";
  };

  virtualisation.oci-containers.containers.invidious-companion = {
    image = "quay.io/invidious/invidious-companion:latest@sha256:1af9181595a226338ee3133cce04b34af4fd6491de12928496ec4df3067a181a";
    podman.user = "invidious-companion";
    environment = {
      HOST = "127.0.0.1";
      PORT = toString companionPort;
      # Its YouTube request counters, at /metrics (Prometheus job
      # invidious-companion).
      SERVER_ENABLE_METRICS = "true";
    };
    environmentFiles = [ "${companionHome}/key.env" ];
    extraOptions = [
      "--network=host"
      # nspawn covers parts of /proc, which a rootless container can't mount.
      "--pid=host"
    ];
  };
  # Rootless, so the container's cgroup is under user@2003, not
  # podman-invidious-companion: the cap goes there, where systemd throttles
  # before it kills and unit-memory-throttle.sh reports it.
  # Peaked at 654M (631M its own) and sat throttled at 640M (2026-12-19).
  systemd.services."user@${toString uid}" = {
    overrideStrategy = "asDropin";
    serviceConfig.MemoryHigh = "896M";
    serviceConfig.MemoryMax = "1120M";
  };
  # Rootless: the user manager owns the container's cgroup. Start it first,
  # stop and restart with it: without it podman fails ("sd-bus call:
  # Permission denied") every 5 s until someone starts it.
  systemd.services.podman-invidious-companion = {
    after = [
      "invidious-companion-key.service"
      "user@${toString uid}.service"
    ];
    requires = [
      "invidious-companion-key.service"
      "user@${toString uid}.service"
    ];
  };

  # compress-proxy's vhost: the browser fetches video through the companion
  # at /companion/ on the public name. Streams, so never buffered.
  services.caddy.virtualHosts."http://:${toString (port + 10000)}".extraConfig = ''
    handle /companion/* {
      reverse_proxy 127.0.0.1:${toString companionPort} {
        flush_interval -1
      }
    }
  '';

  # Numbers are shared with the Proxmox host (PrivateUsers=no): 2003 and
  # 496608-562143 are unused on both sides (2002 is wger).
  users.users.invidious-companion = {
    isSystemUser = true;
    inherit uid;
    group = "invidious-companion";
    home = companionHome;
    homeMode = "750";
    createHome = true;
    # Keeps /run/user/2003, where rootless Podman keeps its runtime state.
    linger = true;
    subUidRanges = [
      {
        startUid = 496608;
        count = 65536;
      }
    ];
    subGidRanges = [
      {
        startGid = 496608;
        count = 65536;
      }
    ];
  };
  users.groups.invidious-companion.gid = uid;
}
