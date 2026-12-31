-- services.reflector -- keeps the mirrorlist sorted by speed on a timer.
--
-- /etc/xdg/reflector/reflector.conf is package-owned, so the timer is enabled
-- here and the country list stays a one-line manual edit.

return {
  name = "reflector",
  summary = "reflector.timer enabled: the pacman mirrorlist is re-ranked periodically.",

  packages = { "reflector" },
  units = { "reflector.timer" },

  warnings = { "the default config ranks mirrors worldwide; put your country in "
    .. "/etc/xdg/reflector/reflector.conf (`--country Brazil`) to stop pulling the "
    .. "fastest mirror on the other side of the planet." },
}
