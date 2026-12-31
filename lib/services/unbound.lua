-- services.unbound -- a validating recursive resolver.
--
-- Arch ships a minimal working unbound.conf and no conf.d directory, so there is
-- nothing honest for this layer to write: enable it, and say what collides.

return {
  name = "unbound",
  summary = "unbound enabled as a local validating resolver on 127.0.0.1:53.",

  packages = { "unbound" },
  units = { "unbound.service" },

  warnings = {
    "port 53 is contested: systemd-resolved's stub listener and dnsmasq both want it. "
    .. "Disable one of them, or move unbound with `interface`/`port` in /etc/unbound/unbound.conf.",
    "Arch's shipped config has no include for a conf.d directory: edit "
    .. "/etc/unbound/unbound.conf itself (package-owned) and check it with `unbound-checkconf`.",
  },
}
