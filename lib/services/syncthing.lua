-- services.syncthing -- one system account, one templated unit.
--
-- syncthing@<user>.service is the packaged template; the account is what makes
-- this a service rather than something that starts when you log in.

return {
  name = "syncthing",
  summary = "Syncthing as a system service on its own account (syncthing@syncthing).",

  packages = { "syncthing" },
  units = { "syncthing@syncthing.service" },
  users = {
    syncthing = {
      isSystemUser = true,
      shell = "/usr/bin/nologin",
      comment = "Syncthing service account",
    },
  },

  warnings = { "the Syncthing web UI listens on 127.0.0.1:8384 with no password "
    .. "until you set one (secrets are not managed yet)." },
}
