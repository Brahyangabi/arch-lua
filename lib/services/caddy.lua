-- services.caddy -- HTTP server that gets TLS certificates by itself.

return {
  name = "caddy",
  summary = "caddy enabled (automatic HTTPS once a site is declared in the Caddyfile).",

  packages = { "caddy" },
  units = { "caddy.service" },

  warnings = { "/etc/caddy/Caddyfile is package-owned: put your sites there (or `caddy fmt`). "
    .. "Caddy needs ports 80 and 443 to obtain certificates." },
}
