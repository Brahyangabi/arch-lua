-- services.tlp -- battery life defaults for laptops.

return {
  name = "tlp",
  summary = "tlp enabled: power saving applied at boot and on AC/battery changes.",

  packages = { "tlp" },
  units = { "tlp.service" },

  warnings = {
    "do not also enable power-profiles-daemon or auto-cpufreq: they fight over the same knobs.",
    "check what it decided with `tlp-stat -s`; settings live in /etc/tlp.d (package-owned).",
  },
}
