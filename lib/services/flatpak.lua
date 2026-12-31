-- services.flatpak -- sandboxed desktop applications.

local types = require("lib.types")

return {
  name = "flatpak",
  summary = "flatpak installed; adding the Flathub remote stays a manual step.",

  packages = { "flatpak" },

  warnings = { "no remote is configured by a package: run "
    .. "`flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo` once. "
    .. "The remote list is live state in /var/lib/flatpak, not a file arch-lua owns." },
}
