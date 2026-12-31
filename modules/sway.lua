-- modules/sway.lua -- the compositor, plus the user units that live with it.
--
-- Shows the two Lua-specific patterns you will use everywhere:
--   * a template that depends on config  -> text = function(cfg) ... end
--   * anything conditional on config     -> lib.mkIf(function(cfg) ... end) <value>

local renderSwayConfig = lib.load("files/sway-config.lua")

return {
  options = {
    services = {
      sway = {
        enable = {
          type = types.bool,
          default = false,
          description = "Enable the sway module (packages, config file, session units).",
        },
        terminal = {
          type = types.str,
          default = "foot",
          description = "Terminal launched by $mod+Return.",
        },
        modifier = {
          type = types.enum({ "Mod4", "Mod1", "Mod5" }),
          default = "Mod4",
          description = "sway $mod key.",
        },
        keyboard = {
          type = types.str,
          default = "br",
          description = "xkb layout.",
        },
        gaps = {
          type = types.port,
          default = 8,
          description = "Gap size in pixels, both inner and outer.",
        },
        extraConfig = {
          type = types.lines,
          default = "",
          description = "Extra lines appended at the end of the generated sway config.",
        },
      },
    },
  },

  config = {
    archLua = {
      packages = lib.mkIf(
        function(cfg) return cfg.services.sway.enable end,
        {
          "sway",
          "swaybg",
          "swayidle",
          "swaylock",
          "xorg-xwayland",
          "wl-clipboard",
          "grim",
          "slurp",
        }
      ),
    },

    files = {
      ["/etc/sway/config"] = lib.mkIf(
        function(cfg) return cfg.services.sway.enable end,
        {
          text = function(cfg) return renderSwayConfig(cfg) end,
          mode = "0644",
        }
      ),
    },

    systemd = {
      user = {
        services = {
          swaybg = lib.mkIf(
            function(cfg) return cfg.services.sway.enable end,
            {
              enable = true,
              exec = "swaybg -m fill -i /usr/share/backgrounds/default.png",
              wantedBy = { "sway-session.target" },
            }
          ),
        },
      },
    },
  },
}
