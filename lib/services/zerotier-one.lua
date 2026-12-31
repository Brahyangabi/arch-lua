-- services.zerotier-one -- a virtual Ethernet network across machines.

return {
  name = "zerotier-one",
  summary = "zerotier-one enabled; joining a network stays a manual step.",

  packages = { "zerotier-one" },
  units = { "zerotier-one.service" },

  warnings = { "the daemon starts with no network: `zerotier-cli join <network-id>` once, "
    .. "then check it with `zerotier-cli listnetworks`. The join is live state in "
    .. "/var/lib/zerotier-one, not a file arch-lua owns." },
}
