-- services.redis -- in-memory store, bound to localhost by default.

return {
  name = "redis",
  summary = "redis enabled (127.0.0.1 only, protected mode on).",

  packages = { "redis" },
  units = { "redis.service" },

  warnings = { "/etc/redis.conf is package-owned and already refuses remote connections; "
    .. "if you expose it, add a password and a bind address there deliberately." },
}
