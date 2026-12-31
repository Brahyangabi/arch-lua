-- services.earlyoom -- a userspace OOM killer that kills early enough to keep
-- the machine responsive instead of swapping itself to death.

return {
  name = "earlyoom",
  summary = "earlyoom enabled: kills the largest process before the kernel OOM killer panics.",

  packages = { "earlyoom" },
  units = { "earlyoom.service" },

  warnings = { "the defaults (kill at 10% memory, SIGTERM first) live in /etc/default/earlyoom, "
    .. "which is package-owned; tune it there if 10% is too aggressive." },
}
