-- services.chrony -- time sync from the network, and the warning that matters:
-- only one NTP client at a time.

return {
  name = "chrony",
  summary = "chrony enabled (NTP client and server-capable daemon).",

  packages = { "chrony" },
  units = { "chronyd.service" },

  warnings = { "keep one time daemon: disable systemd-timesyncd and ntpd if they are "
    .. "enabled, or chrony will not be able to set the clock. /etc/chrony.conf is package-owned." },
}
