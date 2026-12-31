-- services.nftables -- the kernel's own firewall, with the ruleset declared.
--
-- /etc/nftables.conf is not pacman-owned (nftables ships an example elsewhere),
-- so this is one of the few places a service can honestly write the rules.

local types = require("lib.types")

return {
  name = "nftables",
  summary = "nftables enabled, with /etc/nftables.conf written from `ruleset`.",

  options = {
    ruleset = {
      type = types.lines, default = "",
      description = "Contents of /etc/nftables.conf. Empty keeps Arch's shipped (empty) ruleset.",
    },
  },

  packages = { "nftables" },
  units = { "nftables.service" },

  files = function(v)
    if v.ruleset == "" then return {} end
    return {
      ["/etc/nftables.conf"] = { text = v.ruleset, mode = "0644" },
    }
  end,

  warnings = function(v)
    if v.ruleset == "" then
      return { "nftables.service will load an empty ruleset: declare `ruleset` to have a firewall." }
    end
    return { "a bad ruleset makes nftables.service fail at boot; test it with `nft -c -f /etc/nftables.conf`." }
  end,
}
