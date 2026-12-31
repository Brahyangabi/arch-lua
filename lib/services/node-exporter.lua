-- services.node-exporter -- machine metrics for Prometheus to scrape.

return {
  name = "node-exporter",
  summary = "prometheus-node-exporter enabled: CPU, memory, disk and network on :9100.",

  packages = { "prometheus-node-exporter" },
  units = { "prometheus-node-exporter.service" },

  warnings = { "it listens on every interface, not just localhost: to keep it private add "
    .. "NODE_EXPORTER_ARGS=\"--web.listen-address=127.0.0.1:9100\" to "
    .. "/etc/conf.d/prometheus-node-exporter (package-owned) and restart the unit." },
}
