-- services.paccache -- keeps the package cache from growing forever.

return {
  name = "paccache",
  summary = "paccache.timer: old package versions are pruned from /var/cache/pacman/pkg.",

  packages = { "pacman-contrib" },
  units = { "paccache.timer" },

  warnings = { "the timer uses the retention in /etc/conf.d/paccache (package-owned, "
    .. "default: keep 3). More retention means `rollback --packages` can reach further back." },
}
