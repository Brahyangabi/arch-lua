-- services.oomd -- systemd's own OOM handling.

return {
  name = "oomd",
  summary = "systemd-oomd enabled (no package: it is part of systemd).",

  units = { "systemd-oomd.service" },

  warnings = { "do not enable this and `earlyoom` together: two userspace OOM killers "
    .. "will both decide what to kill. systemd-oomd needs ManagedOOMSwap= or "
    .. "ManagedOOMMemoryPressure= on a unit or slice to act on anything." },
}
