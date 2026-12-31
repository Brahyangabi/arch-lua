-- services.gitea -- self-hosted git over HTTP and SSH.

return {
  name = "gitea",
  summary = "gitea enabled (it runs as the `gitea` user the package creates).",

  packages = { "gitea" },
  units = { "gitea.service" },

  warnings = {
    "there is no database yet: either finish the first-run installer on :3000 (SQLite is "
    .. "enough for one person) or point /etc/gitea/app.ini at mariadb/postgresql.",
    "the shipped unit keeps most of the filesystem read-only: repositories live in "
    .. "/var/lib/gitea and config in /etc/gitea, so any custom path needs a drop-in "
    .. "with ReadWritePaths=.",
    "if the `gitea` account was created with an expiry date, SSH pushes fail with "
    .. "`Your account has expired`: `usermod -e '' gitea` fixes it.",
  },
}
