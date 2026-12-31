-- services.postgresql -- enabled, with the initdb step called out, because a
-- postgres that has never been initialised fails to start and says very little.

return {
  name = "postgresql",
  summary = "postgresql enabled; the cluster still needs `initdb` once.",

  packages = { "postgresql" },
  units = { "postgresql.service" },

  warnings = {
    "initialise the cluster before the first start: "
    .. "`sudo -iu postgres initdb -D /var/lib/postgres/data`.",
    "a major version upgrade (15 -> 16) needs `pg_upgrade`; the service will not do it for you.",
  },
}
