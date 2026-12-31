-- services.podman -- rootless containers, with the two knobs people actually
-- reach for: docker compatibility and the API socket.

local types = require("lib.types")

return {
  name = "podman",
  summary = "podman (rootless), optionally podman-docker and podman.socket.",

  options = {
    dockerCompat = {
      type = types.bool, default = false,
      description = "Install podman-docker, so `docker` commands hit podman.",
    },
    api = {
      type = types.bool, default = false,
      description = "Enable podman.socket (the Docker-compatible API).",
    },
  },

  packages = function(v)
    local out = { "podman" }
    if v.dockerCompat then out[#out + 1] = "podman-docker" end
    return out
  end,
  units = function(v)
    if v.api then return { "podman.socket" } end
    return {}
  end,

  warnings = { "rootless container storage lives in the user's home and needs a subuid/subgid "
    .. "range: check /etc/subuid has an entry for the account (`grep $USER /etc/subuid`), "
    .. "or `podman info` will refuse to run." },
}
