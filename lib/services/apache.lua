-- services.apache -- httpd, enabled. The config is Arch's; there is no drop-in
-- directory in a stock httpd.conf, so this service does not pretend to own it.

return {
  name = "apache",
  summary = "Apache httpd enabled, serving /srv/http.",

  packages = { "apache" },
  units = { "httpd.service" },

  warnings = { "/etc/httpd/conf/httpd.conf is package-owned; extra LoadModule/Include lines "
    .. "are yours to add (Arch ships conf/extra/*.conf examples disabled). "
    .. "Port 80 conflicts with any other web server you enable." },
}
