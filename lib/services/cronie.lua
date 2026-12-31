-- services.cronie -- the traditional cron daemon.

return {
  name = "cronie",
  summary = "cronie enabled: cron jobs from /etc/crontab and user crontabs.",

  packages = { "cronie" },
  units = { "cronie.service" },

  warnings = { "systemd timers are the native alternative; a job that must survive a missed "
    .. "boot belongs in a timer with Persistent=true, not in cron." },
}
