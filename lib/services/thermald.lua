-- services.thermald -- thermal management for Intel CPUs.

return {
  name = "thermald",
  summary = "thermald enabled: Intel's thermal daemon, keeping the CPU inside limits.",

  packages = { "thermald" },
  units = { "thermald.service" },

  warnings = { "thermald only knows Intel CPUs: on AMD it starts and does nothing. "
    .. "It works alongside tlp rather than replacing it." },
}
