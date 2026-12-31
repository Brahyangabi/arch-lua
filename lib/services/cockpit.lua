-- services.cockpit -- a web console for the machine.

return {
  name = "cockpit",
  summary = "cockpit.socket enabled: a web console on https://<host>:9090.",

  packages = { "cockpit" },
  units = { "cockpit.socket" },

  warnings = {
    "it listens on 0.0.0.0:9090 with a self-signed certificate: bind it to localhost with a "
    .. "drop-in on cockpit.socket, or open the port deliberately.",
    "root login through cockpit is disabled by default (/etc/cockpit/disallowed-users); "
    .. "log in as a normal account in the wheel group instead.",
  },
}
