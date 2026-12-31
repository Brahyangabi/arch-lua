-- services.ufw -- the firewall front end, enabled.
--
-- ufw keeps its rules in /etc/ufw/*.conf, which the package owns, so this
-- service installs and enables it and says plainly that the policy is still
-- yours to set.

return {
  name = "ufw",
  summary = "ufw installed and enabled; the rules themselves are still yours to set.",

  packages = { "ufw" },
  units = { "ufw.service" },

  warnings = {
    "ufw starts with the policy from /etc/ufw/ufw.conf, which the package owns: "
    .. "run `ufw default deny incoming` and `ufw allow <port>` once, or edit that file.",
    "if sshd is on a non-default port, allow it before the first reboot: `ufw allow 2222/tcp`.",
  },
}
