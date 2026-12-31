-- services.bolt -- Thunderbolt device authorisation.

return {
  name = "bolt",
  summary = "bolt enabled: Thunderbolt devices are authorised over D-Bus, not blindly.",

  packages = { "bolt" },
  units = { "bolt.service" },

  warnings = { "a new dock or eGPU has to be authorised once: `boltctl list`, then "
    .. "`boltctl authorize <uuid>` (or `boltctl enroll` to trust it permanently)." },
}
