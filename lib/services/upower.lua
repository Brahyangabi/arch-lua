-- services.upower -- the battery and power-source daemon desktops read from.

return {
  name = "upower",
  summary = "upower enabled: battery level, AC state and power events over D-Bus.",

  packages = { "upower" },
  units = { "upower.service" },
}
