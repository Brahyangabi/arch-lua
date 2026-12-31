-- services.tailscale -- the daemon. Joining a tailnet needs a credential, and a
-- credential is a secret arch-lua cannot hold yet, so the login stays a manual
-- step and the warning says so instead of implying the service is finished.

return {
  name = "tailscale",
  summary = "tailscaled enabled; joining a tailnet is still a manual `tailscale up`.",

  packages = { "tailscale" },
  units = { "tailscaled.service" },

  warnings = { "tailscaled is enabled but not logged in: run `tailscale up` once "
    .. "(the auth key is a secret, and secrets are not managed yet)." },
}
