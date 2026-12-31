-- services.avahi -- mDNS/DNS-SD, which is what makes printers and `.local`
-- names appear without anyone typing an IP address.

local types = require("lib.types")

return {
  name = "avahi",
  summary = "Avahi enabled; optionally nss-mdns so `.local` names resolve.",

  options = {
    nss = {
      type = types.bool, default = true,
      description = "Install nss-mdns (needed for name resolution, not only discovery).",
    },
  },

  packages = function(v)
    local out = { "avahi" }
    if v.nss then out[#out + 1] = "nss-mdns" end
    return out
  end,
  units = { "avahi-daemon.service" },

  warnings = { "nss-mdns only resolves `.local` once `mdns_minimal [NOTFOUND=return]` is in "
    .. "the `hosts:` line of /etc/nsswitch.conf, which the package owns: add it by hand." },
}
