-- services.mariadb -- the MySQL-compatible database, enabled.

return {
  name = "mariadb",
  summary = "mariadb enabled; the data directory still needs one initdb.",

  packages = { "mariadb" },
  units = { "mariadb.service" },

  warnings = {
    "the data directory is empty on a fresh install and mariadb.service will refuse to start: "
    .. "run `mariadb-install-db --user=mysql --basedir=/usr --datadir=/var/lib/mysql` once.",
    "after a major upgrade run `mariadb-upgrade`; configuration is /etc/my.cnf.d (package-owned).",
  },
}
