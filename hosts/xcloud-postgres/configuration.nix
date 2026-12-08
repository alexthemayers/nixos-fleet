{ ... }:
{
  networking.hostName = "xcloud-postgres";

  # Vector keeps the fleet cap (192M/256M, config/observability.nix): it sat
  # at 80% of the old 96M. Killed before Postgres if memory runs out.
  systemd.services.vector.serviceConfig.OOMScoreAdjust = 300;

  # Prefer killing a runaway exporter over Postgres.
  systemd.services.postgresql.serviceConfig.OOMScoreAdjust = -300;

  systemd.services.prometheus-node-exporter.serviceConfig.MemoryMax = "48M";
  systemd.services.prometheus-postgres-exporter.serviceConfig.MemoryMax = "48M";
  systemd.services.prometheus-pgbouncer-exporter.serviceConfig.MemoryMax = "48M";
  systemd.services.prometheus-systemd-exporter.serviceConfig.MemoryMax = "48M";
  systemd.services.prometheus-smokeping-exporter.serviceConfig.MemoryMax = "64M";
}
