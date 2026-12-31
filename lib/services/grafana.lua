-- services.grafana -- dashboards in front of Prometheus and friends.

return {
  name = "grafana",
  summary = "grafana enabled on :3000; data sources and dashboards are yours to add.",

  packages = { "grafana" },
  units = { "grafana.service" },

  warnings = {
    "the first login is admin/admin and it is exposed on every interface: change it, and "
    .. "put it behind a reverse proxy or a firewall rule before it leaves the LAN.",
    "/etc/grafana.ini and /etc/grafana/provisioning are package-owned; storage is sqlite in "
    .. "/var/lib/grafana unless you configure a database.",
  },
}
