-- hosts/desktop.lua -- everything specific to this machine.
--
-- Only overrides live here: the shared behaviour comes from modules/.

return {
  imports = {
    "modules/base.lua",
    "modules/sway.lua",
  },

  config = {
    archLua = {
      hostName = "desktop";

      -- Merged with modules/base.lua's list (list types concatenate).
      packages = {
        "neovim",
        "ripgrep",
        "fd",
        "jq",
        "htop",
        "networkmanager",
        "pipewire",
        "pipewire-pulse",
        "wireplumber",
        "noto-fonts",
        "ttf-jetbrains-mono",
        "wofi",
      };

      -- Additive by default; flip to true once you trust the diff.
      prune = false;
    };

    services = {
      sway = {
        enable = true;
        terminal = "foot";
        keyboard = "br";
        gaps = 10;
        extraConfig = lib.dedent([[
          # host specific extras
          bindsym $mod+Shift+s exec grim -g "$(slurp)" - | wl-copy
        ]]);
      };
    };

    users = {
      users = {
        brahyan = {
          groups = { "wheel", "video", "audio" };
          shell = "/bin/bash";
          comment = "Brahyan";
        };
      };
    };

    files = {
      -- A plain literal instead of a template: both forms are fine.
      ["/etc/vconsole.conf"] = {
        text = "KEYMAP=br-abnt2\nFONT=Lat2-Terminus16\n";
        mode = "0644";
      };

      -- mkIf with a condition that reads other options; the file only exists
      -- when sway is enabled.
      ["/etc/sway/host-extra.conf"] = lib.mkIf(
        function(cfg) return cfg.services.sway.enable end,
        {
          text = lib.dedent([[
            # host specific sway overrides
            workspace 1 output DP-1
            workspace 2 output DP-1
          ]]);
        }
      );
    };

    systemd = {
      services = {
        ["fstrim.timer"] = { enable = true };
      };
    };
  },

  assertions = {
    {
      assertion = function(cfg) return next(cfg.users.users) ~= nil end,
      message = "hosts/desktop.lua declares no users at all",
    },
  },
}
