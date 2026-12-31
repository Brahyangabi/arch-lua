-- services.sddm -- a graphical login screen.

return {
  name = "sddm",
  summary = "SDDM enabled: a graphical login, starting the session you pick.",

  packages = { "sddm" },
  units = { "sddm.service" },

  warnings = { "enable this only if you want a display manager: it takes over the TTY and "
    .. "starts the session itself, which is a different setup from logging in on the console "
    .. "and running a compositor by hand. /etc/sddm.conf is package-owned." },
}
