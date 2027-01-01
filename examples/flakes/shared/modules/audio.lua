-- input:shared/modules/audio.lua -- the audio stack, shared by every machine.
--
-- This file lives in another repository: the profile reaches it as
-- "input:shared/modules/audio.lua". It declares its own options (audio.*), so a
-- host only has to say what is different on that machine.

return {
  options = {
    audio = {
      enable = {
        type = types.bool, default = true,
        description = "pipewire stack on this machine.",
      },
      bluetooth = {
        type = types.bool, default = false,
        description = "bluez, for headphones and controllers.",
      },
      quantum = {
        type = types.int, default = 1024,
        description = "pipewire default.clock.quantum (lower is lower latency, more CPU).",
      },
    },
  },

  config = {
    archLua = {
      packages = lib.mkIf(function(cfg) return cfg.audio.enable end, {
        "pipewire", "wireplumber", "pipewire-pulse", "pipewire-alsa",
      }),
    },

    services = {
      -- the services layer names the packages, the unit and the warnings
      pipewire = { enable = lib.mkIf(function(cfg) return cfg.audio.enable end, true) },
      bluetooth = { enable = lib.mkIf(function(cfg) return cfg.audio.bluetooth end, true) },
    },

    files = {
      ["/etc/pipewire/pipewire.conf.d/10-quantum.conf"] =
        lib.mkIf(function(cfg) return cfg.audio.enable end, {
          text = function(cfg)
            return table.concat({
              "# Written by arch-lua, from input:shared/modules/audio.lua.",
              "context.properties = {",
              "  default.clock.quantum = " .. tostring(cfg.audio.quantum),
              "}",
            }, "\n") .. "\n"
          end,
          mode = "0644",
        }),
    },
  },
}
