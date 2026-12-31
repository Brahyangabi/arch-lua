-- services.iio-sensor-proxy -- accelerometer and ambient light via D-Bus.

return {
  name = "iio-sensor-proxy",
  summary = "iio-sensor-proxy enabled: screen rotation and backlight from IIO sensors.",

  packages = { "iio-sensor-proxy" },
  units = { "iio-sensor-proxy.service" },

  warnings = { "useful on tablets and convertibles; on a desktop with no IIO sensors it "
    .. "starts and exposes nothing." },
}
