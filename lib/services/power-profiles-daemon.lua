-- services.power-profiles-daemon -- the D-Bus power profile switch desktop
-- environments drive.

return {
  name = "power-profiles-daemon",
  summary = "power-profiles-daemon enabled (performance / balanced / power-saver).",

  packages = { "power-profiles-daemon" },
  units = { "power-profiles-daemon.service" },

  warnings = { "pick one power manager: tlp and auto-cpufreq do the same job differently and "
    .. "will conflict. Check the current profile with `powerprofilesctl get`." },
}
