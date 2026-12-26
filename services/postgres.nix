# PostgreSQL 19 for every app, in the proxmox container (docs/services/postgres.md).
# Data is the ssd/postgres dataset (recordsize 16K), bound in at
# /var/lib/postgresql. Apps connect over the Unix socket with peer auth (no
# passwords); Keycloak's JDBC driver can't, so it alone uses 127.0.0.1.
{
  config,
  pkgs,
  lib,
  ...
}:
let
  pg = config.services.postgresql.package;
  # Owned by their app's user. Immich's (with its extensions) comes from
  # services.immich.database, Vaultwarden's from configurePostgres, Mealie's
  # and Invidious' from their module's database.createLocally.
  databases = [
    "bazarr"
    "gitlab"
    "grafana"
    "invoices"
    "keycloak"
    "lidarr"
    "ntfy-sh"
    "pinchflat"
    "prowlarr"
    "radarr"
    "rustfin"
    "sonarr"
    "vikunja"
    "wger"
  ];
in
{
  services.postgresql = {
    enable = true;
    package = pkgs.postgresql_19;
    ensureDatabases = databases;
    ensureUsers = map (name: {
      inherit name;
      ensureDBOwnership = true;
    }) databases;

    # Keycloak and wger's PowerSync are the only TCP clients. 127.0.0.1 is the host's loopback too
    # (host network), so it needs its password.
    authentication = lib.mkForce ''
      local all all              peer
      host  all all 127.0.0.1/32 scram-sha-256
      host  all all ::1/128      scram-sha-256
    '';

    settings = {
      listen_addresses = lib.mkForce "127.0.0.1,::1";
      # The whole cluster was 1.6 GB (2026-12-11); it fits with room to grow.
      shared_buffers = "4GB";
      effective_cache_size = "16GB";
      work_mem = "16MB";
      maintenance_work_mem = "512MB";
      max_connections = 200;
      max_worker_processes = 10;
      max_parallel_workers = 6;
      max_parallel_workers_per_gather = 2;
      max_parallel_maintenance_workers = 2;
      random_page_cost = "1.1";
      effective_io_concurrency = 200;
      jit = "off";

      # ZFS is copy-on-write: a page is never half-written, and preallocating
      # or recycling WAL files only costs writes.
      full_page_writes = "off";
      wal_init_zero = "off";
      wal_recycle = "off";
      max_wal_size = "2GB";
      checkpoint_timeout = "15min";
      checkpoint_completion_target = 0.9;

      # wger's PowerSync reads changes through a logical replication slot.
      # A slot whose reader is gone keeps WAL forever; past this cap
      # Postgres invalidates it instead (PostgresReplicationSlotInactive).
      wal_level = "logical";
      max_slot_wal_keep_size = "10GB";

      # To the journal; the host's Vector ships it.
      # user@database on every client's line: an error names its app.
      log_line_prefix = "[%p] %q%u@%d ";
      log_min_duration_statement = 1000;
      log_checkpoints = "on";
      log_lock_waits = "on";
    };
  };

  # Not yet measured here: 4 GB of shared buffers plus backends. Keeps every
  # MemoryHigh plus the 40 GiB ARC under the host's 94 GiB (docs/decisions.md).
  systemd.services.postgresql.serviceConfig = {
    MemoryHigh = "6G";
    MemoryMax = "7680M";
  };

  # Keycloak's and wger's passwords are their own secrets; set the roles to
  # match. wger's role is also PowerSync's replication source
  # (postgres/wger_password: services/wger.nix).
  sops.secrets."postgres/keycloak_password".owner = "postgres";
  sops.secrets."postgres/wger_password".owner = "postgres";
  systemd.services.postgresql-setup.serviceConfig.ExecStartPost = [
    # psql reads the files itself (backticks drop the newline), so no
    # password is ever in an argv.
    (pkgs.writeShellScript "postgres-role-passwords" ''
      set -euo pipefail
      ${pg}/bin/psql -v ON_ERROR_STOP=1 -tA <<'SQL'
      \set pw `cat ${config.sops.secrets."postgres/keycloak_password".path}`
      \set wpw `cat ${config.sops.secrets."postgres/wger_password".path}`
      ALTER ROLE keycloak WITH PASSWORD :'pw';
      ALTER ROLE wger WITH REPLICATION PASSWORD :'wpw';
      SQL
    '')
  ];

  services.prometheus.exporters.postgres = {
    enable = true;
    runAsLocalSuperUser = true;
    # Off by default in 0.20. PG17 moved checkpoint stats here; postmaster
    # gives pg_postmaster_start_time_seconds for the postgres_exporter board.
    extraFlags = [
      "--collector.postmaster"
      "--collector.stat_checkpointer"
    ];
  };

  # Nightly dumps straight onto ssd/backup-relay (sanoid snapshots it daily).
  # Each run keeps its own file for 30 days. tmpfiles can't drop them: it
  # refuses a postgres directory inside backup-relay's (2026-12-26).
  services.postgresqlBackup = {
    enable = true;
    backupAll = true;
    compression = "zstd";
    location = "/mnt/nfs/backup-relay/postgres_backups";
    startAt = "*-*-* 02:00:00";
  };
  # Persistent keeps the last-trigger stamp across a reboot, or
  # BackupTimerStale fires on a healthy backup.
  systemd.timers.postgresqlBackup.timerConfig.Persistent = true;
  systemd.services.postgresqlBackup = {
    unitConfig.RequiresMountsFor = [ "/mnt/nfs/backup-relay" ];
    postStart = ''
      cd /mnt/nfs/backup-relay/postgres_backups
      mv all.sql.zstd "all_$(${pkgs.coreutils}/bin/date +%Y-%m-%d_%H-%M-%S).sql.zstd"
      ${pkgs.findutils}/bin/find . -maxdepth 1 -type f -name 'all_*.sql.zstd' -mtime +30 -delete
    '';
  };
  # /mnt/nfs/backup-relay is 0750 backup-relay: postgres must be in the group
  # to reach postgres_backups (every nightly dump failed from 2026-12-12 until this).
  users.users.postgres.extraGroups = [ "backup-relay" ];

  # A nixpkgs bump that moves glibc changes the collation version; every
  # database then needs its text indexes rebuilt (docs/services/postgres.md).
  # Written to the host node exporter's textfile directory (bound in).
  systemd.services.postgres-collation-metric = {
    description = "Write Postgres collation drift metrics for node_exporter";
    after = [ "postgresql.target" ];
    path = [
      pg
      pkgs.coreutils
    ];
    environment = {
      PSQL = "psql -h /run/postgresql";
      PROM_DIR = "/var/lib/prometheus-node-exporter";
    };
    serviceConfig = {
      Type = "oneshot";
      User = "postgres";
      SupplementaryGroups = [ "node-exporter" ];
      ExecStart = "${pkgs.bash}/bin/bash ${../scripts/postgres-collation-metric.sh}";
    };
  };
  systemd.timers.postgres-collation-metric = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "2min";
      OnUnitActiveSec = "5min";
    };
  };
}
