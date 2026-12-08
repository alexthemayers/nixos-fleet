{ ... }:
{
  networking.hostName = "xcloud-postgres";

  # Vector keeps the fleet cap (config/observability.nix): it sat at 80% of
  # an old 96M override. Killed before Postgres if memory runs out.
  systemd.services.vector.serviceConfig.OOMScoreAdjust = 300;

  # Prefer killing a runaway exporter over Postgres.
  systemd.services.postgresql.serviceConfig.OOMScoreAdjust = -300;

  systemd.services.prometheus-postgres-exporter.serviceConfig.MemoryHigh = "32M";
  systemd.services.prometheus-postgres-exporter.serviceConfig.MemoryMax = "40M";
  systemd.services.prometheus-pgbouncer-exporter.serviceConfig.MemoryHigh = "32M";
  systemd.services.prometheus-pgbouncer-exporter.serviceConfig.MemoryMax = "40M";
}
