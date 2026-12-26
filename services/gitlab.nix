# GitLab CE in the proxmox container, from our copy of nixpkgs' packages
# (packages/gitlab, bumped with `make update-gitlab`).
# State: /var/gitlab/state (repos, uploads, artifacts) and the registry's
# blobs, both bound from the host's ssd pool. Database in this container
# (services/postgres.nix). docs/services/gitlab.md
{
  config,
  lib,
  pkgs,
  ...
}:
let
  secret = name: {
    owner = "gitlab";
    restartUnits = [ "gitlab.service" ];
  };
  secretPath = name: config.sops.secrets.${name}.path;
  registryKeys = "/var/lib/gitlab-registry-keys";
in
{
  nixpkgs.overlays = [ (final: prev: import ../packages/gitlab final) ];

  sops.secrets = lib.genAttrs [
    "gitlab/secret"
    "gitlab/otp"
    "gitlab/db_encryption_secret"
    "gitlab/jws"
    "gitlab/root_password"
    "gitlab/client_secret"
    "gitlab/active_record/primary"
    "gitlab/active_record/deterministic"
    "gitlab/active_record/salt"
  ] secret;

  services.gitlab = {
    enable = true;
    host = "gitlab.alexmayers.co.za";
    port = 443;
    https = true;
    statePath = "/var/gitlab/state";

    # Local socket, peer auth; the database is services/postgres.nix's.
    databaseCreateLocally = false;
    databaseName = "gitlab";
    databaseUsername = "gitlab";

    initialRootEmail = "a.mayers102@gmail.com";
    initialRootPasswordFile = secretPath "gitlab/root_password";
    secrets = {
      secretFile = secretPath "gitlab/secret";
      otpFile = secretPath "gitlab/otp";
      dbFile = secretPath "gitlab/db_encryption_secret";
      jwsFile = secretPath "gitlab/jws";
      activeRecordPrimaryKeyFile = secretPath "gitlab/active_record/primary";
      activeRecordDeterministicKeyFile = secretPath "gitlab/active_record/deterministic";
      activeRecordSaltFile = secretPath "gitlab/active_record/salt";
    };

    puma.workers = 2;
    puma.threadsMin = 1;
    puma.threadsMax = 4;
    sidekiq.concurrency = 10;
    extraEnv = {
      RUBY_GC_MALLOC_LIMIT = "67108864";
      RUBY_GC_MALLOC_LIMIT_MAX = "134217728";
      RUBY_GC_OLDMALLOC_LIMIT = "67108864";
      RUBY_GC_OLDMALLOC_LIMIT_MAX = "134217728";
      RUBY_GC_MALLOC_LIMIT_GROWTH_FACTOR = "1.05";
    };

    # 03:00, after the 02:00 Postgres dump; copied to the backup relay below.
    backup = {
      startAt = "03:00";
      keepTime = 48;
    };

    registry = {
      enable = true;
      externalAddress = "registry.alexmayers.co.za";
      externalPort = 443;
      certFile = "${registryKeys}/registry.crt";
      keyFile = "${registryKeys}/registry.key";
      storagePath = "/var/lib/gitlab-container-registry";
      databaseCreateLocally = false;
      settings = {
        # Filesystem metadata, as on Omnibus.
        database.enabled = false;
        # The module sets delete.enabled, which the registry doesn't read: it
        # answered 405 to every delete, clean-up policies included.
        storage.delete.enabled = true;
        http.addr = ":5005";
        # Prometheus metrics; tailnet only (the host's firewall).
        http.debug = {
          addr = ":5001";
          prometheus.enabled = true;
        };
      };
    };

    # nixpkgs' sendmail arguments are text, but the mail gem wants a list: every
    # mail job crashed before GitLab saw that email is off.
    extraGitlabRb = ''
      ActionMailer::Base.sendmail_settings = { arguments: [ "-i" ] }
    '';

    extraConfig = {
      gitlab = {
        # The container has no mailer.
        email_enabled = false;
        # xcloud-caddy reaches us over the tailnet.
        trusted_proxies = [ "100.64.0.0/10" ];
      };
      gravatar.enabled = true;
      # Prometheus scrapes Sidekiq over the tailnet (job gitlab-sidekiq).
      # GitLab reads `enabled`; the module's own `enable` does nothing.
      monitoring.sidekiq_exporter = {
        enabled = true;
        address = "0.0.0.0";
        port = 8082;
      };
      monitoring.ip_whitelist = [
        "127.0.0.0/8"
        "100.64.0.0/10"
      ];
      # The module points the API at the external address over http.
      registry.api_url = "http://127.0.0.1:5005/";
      omniauth = {
        enabled = true;
        allow_single_sign_on = [ "openid_connect" ];
        block_auto_created_users = true;
        auto_link_user = [ "openid_connect" ];
        auto_sign_in_with_provider = "openid_connect";
        providers = [
          {
            name = "openid_connect";
            label = "Keycloak";
            args = {
              name = "openid_connect";
              scope = [
                "openid"
                "profile"
                "email"
              ];
              response_type = "code";
              issuer = "https://identity.alexmayers.co.za/realms/master";
              client_auth_method = "basic";
              discovery = true;
              uid_field = "preferred_username";
              client_options = {
                identifier = "gitlab";
                secret._secret = secretPath "gitlab/client_secret";
                redirect_uri = "https://gitlab.alexmayers.co.za/users/auth/openid_connect/callback";
              };
            };
          }
        ];
      };
    };
  };

  # The registry signs nothing users keep: its token key can be new.
  systemd.services.gitlab-registry-keys = {
    description = "Make the GitLab registry token key";
    wantedBy = [ "gitlab-container-registry.service" ];
    before = [
      "gitlab-container-registry.service"
      "gitlab-config.service"
    ];
    requiredBy = [ "gitlab-config.service" ];
    serviceConfig.Type = "oneshot";
    path = [ pkgs.openssl ];
    script = ''
      install -d -m 0755 -o root -g root ${registryKeys}
      if [ ! -s ${registryKeys}/registry.key ]; then
        openssl req -x509 -newkey rsa:4096 -nodes -days 3650 -subj /CN=gitlab-issuer \
          -keyout ${registryKeys}/registry.key -out ${registryKeys}/registry.crt
      fi
      chown gitlab:gitlab ${registryKeys}/registry.key
      chmod 0400 ${registryKeys}/registry.key
      chmod 0444 ${registryKeys}/registry.crt
    '';
  };

  # Keep the last-trigger stamp across a reboot: without it BackupTimerStale
  # fires on a healthy backup (config/eval-guards.nix).
  systemd.timers.gitlab-backup.timerConfig.Persistent = true;

  # Off-host copy: the backup relay.
  systemd.services.gitlab-backup.serviceConfig.ExecStartPost =
    "+${pkgs.bash}/bin/bash -c 'install -m 0600 -o backup-relay -g backup-relay \"$(ls -t /var/gitlab/state/backup/*_gitlab_backup.tar | head -1)\" /mnt/nfs/backup-relay/gitlab_backups/'";

  # Caps from peaks on 2026-12-08: puma 3.3G, sidekiq 1.9G, gitaly 0.9G
  # (mostly page cache), workhorse/registry/redis/nginx under 100M.
  systemd.services.gitlab.serviceConfig = {
    MemoryHigh = "4352M";
    MemoryMax = "5504M";
  };
  # Its own metrics directory: nixpkgs shares /run/gitlab with Puma, so both
  # scrapes return everything twice and each start wipes the other's metrics.
  systemd.services.gitlab-sidekiq.environment.prometheus_multiproc_dir =
    lib.mkForce "/run/gitlab-sidekiq";
  systemd.services.gitlab-sidekiq.serviceConfig = {
    RuntimeDirectory = "gitlab-sidekiq";
    MemoryHigh = "2688M";
    MemoryMax = "3456M";
  };
  systemd.services.gitaly.serviceConfig = {
    MemoryHigh = "1152M";
    MemoryMax = "1440M";
  };
  systemd.services.gitlab-workhorse.serviceConfig = {
    MemoryHigh = "160M";
    MemoryMax = "200M";
  };
  # Froze at 160M for 7 hours, and every CI job with it (2026-12-24): 173M of
  # its own memory, and the swap was full, so nothing could be reclaimed.
  systemd.services.gitlab-container-registry.serviceConfig = {
    MemoryHigh = "640M";
    MemoryMax = "800M";
    Restart = "on-failure";
    RestartSec = "5s";
  };
  # Restart: the host's OOM killer took it at 03:26 on 2026-12-13 (a ZFS
  # scrub on top of the nightly load), and GitLab failed every request that
  # needed Redis until someone started it again.
  systemd.services.redis-gitlab.serviceConfig = {
    MemoryHigh = "32M";
    MemoryMax = "40M";
    Restart = "on-failure";
    RestartSec = "5s";
  };
  systemd.services.nginx.serviceConfig = {
    MemoryHigh = "32M";
    MemoryMax = "40M";
  };

  # Workhorse listens only on a socket; xcloud-caddy needs TCP.
  services.nginx = {
    enable = true;
    recommendedProxySettings = false;
    virtualHosts.gitlab = {
      listen = [
        {
          addr = "0.0.0.0";
          port = 8080;
        }
      ];
      locations."/" = {
        proxyPass = "http://unix:/run/gitlab/gitlab-workhorse.socket";
        # Live UI updates (/-/cable) are websockets.
        proxyWebsockets = true;
        extraConfig = ''
          client_max_body_size 0;
          proxy_read_timeout 300;
          proxy_request_buffering off;
          proxy_buffering off;
          proxy_set_header Host $host;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto https;
          proxy_set_header X-Forwarded-Ssl on;
        '';
      };
    };
  };
  users.users.nginx.extraGroups = [ "gitlab" ];
}
