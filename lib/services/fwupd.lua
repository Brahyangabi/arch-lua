-- services.fwupd -- firmware updates from Linux.

return {
  name = "fwupd",
  summary = "fwupd installed, with fwupd-refresh.timer for metadata updates.",

  packages = { "fwupd" },
  units = { "fwupd-refresh.timer" },

  warnings = { "fwupd.service is D-Bus activated, so it is not enabled here. "
    .. "Check what this machine exposes with `fwupdmgr get-devices`." },
}
