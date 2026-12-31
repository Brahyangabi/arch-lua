-- services.bluetooth -- the daemon and the tools that talk to it.

return {
  name = "bluetooth",
  summary = "BlueZ: bluetoothd enabled, bluetoothctl and friends installed.",

  packages = { "bluez", "bluez-utils" },
  units = { "bluetooth.service" },
}
