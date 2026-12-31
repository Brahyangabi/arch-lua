-- services.pipewire -- the modern audio stack, as a set of packages.
--
-- The sockets are *user* units shipped with the package and enabled by its
-- systemd preset, so there is no unit for this layer to enable: getting the
-- packages right is the whole job, and getting them wrong (a stray pulseaudio)
-- is the whole failure mode.

local types = require("lib.types")

return {
  name = "pipewire",
  summary = "pipewire + wireplumber; ALSA and JACK compatibility optional.",

  options = {
    alsa = { type = types.bool, default = true, description = "Install pipewire-alsa (ALSA apps)." },
    jack = { type = types.bool, default = true, description = "Install pipewire-jack (JACK apps, DAWs)." },
    pulse = { type = types.bool, default = true, description = "Install pipewire-pulse (replaces PulseAudio)." },
    extras = {
      type = types.listOf(types.package), default = {},
      description = "Extra audio packages, e.g. lib32-pipewire for 32-bit games.",
    },
  },

  packages = function(v)
    local out = { "pipewire", "wireplumber" }
    if v.pulse then out[#out + 1] = "pipewire-pulse" end
    if v.alsa then out[#out + 1] = "pipewire-alsa" end
    if v.jack then out[#out + 1] = "pipewire-jack" end
    for _, p in ipairs(v.extras) do out[#out + 1] = p end
    return out
  end,

  warnings = { "pipewire.socket and pipewire-pulse.socket are user units enabled by the package "
    .. "preset: log out and back in. If pulseaudio is installed it will hold the sound devices; "
    .. "remove it rather than disabling the socket." },
}
