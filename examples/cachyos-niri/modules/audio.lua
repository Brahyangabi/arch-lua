-- modules/audio.lua -- pipewire end to end, plus the music stack.
--
-- The `lib32-` pipewire packages are here because 32-bit games need them to
-- have sound at all; that is the kind of thing a declarative profile should
-- stop you from rediscovering.

return {
  config = {
    archLua = {
      packages = lib.mkIf(function(cfg) return cfg.audio.enable end, {
        "pipewire", "pipewire-audio", "pipewire-alsa", "pipewire-pulse",
        "pipewire-jack", "wireplumber", "libpipewire", "lib32-pipewire",
        "gst-plugin-pipewire", "alsa-utils", "alsa-plugins", "alsa-ucm-conf",
        "pavucontrol", "playerctl", "easyeffects", "calf", "lsp-plugins",
        "lsp-plugins-lv2", "lsp-plugins-vst", "lsp-plugins-vst3",
        "rnnoise", "webrtc-audio-processing", "sof-firmware",
        -- music
        "mpd", "mpc", "rmpc", "cava", "mpv",
      }),

      aurPackages = lib.mkIf(function(cfg) return cfg.audio.enable end, {
        "mpd-mpris",
      }),
    },

    systemd = {
      user = {
        services = {
          ["mpd"] = lib.mkIf(function(cfg) return cfg.audio.enable end,
            { enable = true }),
        },
      },
    },
  },
}
