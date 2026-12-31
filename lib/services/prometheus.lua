-- services.prometheus -- the metrics server itself.

return {
  name = "prometheus",
  summary = "prometheus enabled on :9090, storing in /var/lib/prometheus.",

  packages = { "prometheus" },
  units = { "prometheus.service" },

  warnings = {
    "Arch's shipped /etc/prometheus/prometheus.yml only scrapes prometheus itself: add "
    .. "`job_name`/`static_configs` targets there (package-owned) and `systemctl reload prometheus`.",
    "the storage grows without a limit you set: check the retention in the shipped unit "
    .. "(`systemctl cat prometheus`).",
  },
}
