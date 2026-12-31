-- services.smartd -- disk health monitoring from smartmontools.

return {
  name = "smartd",
  summary = "smartd enabled; it warns on SMART failures once devices are configured.",

  packages = { "smartmontools" },
  units = { "smartd.service" },

  warnings = {
    "/etc/smartd.conf is package-owned and ships with DEVICESCAN commented out, so smartd "
    .. "starts and monitors nothing: uncomment DEVICESCAN (or list the disks) by hand.",
    "check the discs once with `smartctl -a /dev/nvme0` before trusting the reports.",
  },
}
