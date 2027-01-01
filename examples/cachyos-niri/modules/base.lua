-- modules/base.lua -- the option surface. Import this first, always.
--
-- Every other module reads these options and adds to the lists; nothing here
-- installs anything by itself except the handful of packages that make an Arch
-- system bootable.

return {
  options = {
    archLua = {
      hostName = { type = types.str, description = "Machine name; must match a host in flake-or-init.lua." },
      packages = { type = types.listOf(types.package), default = {}, description = "Explicit pacman packages. Lists concatenate across modules." },
      aurPackages = { type = types.listOf(types.package), default = {}, description = "AUR packages, built with archLua.aurHelper." },
      allowAur = { type = types.bool, default = true, description = "Set false to make aurPackages an evaluation error." },
      aurHelper = { type = types.str, default = "paru", description = "AUR helper for aurPackages." },
      prune = { type = types.bool, default = false, description = "Remove explicit packages that are not declared. Off: additive." },
      keepPackages = { type = types.listOf(types.package), default = {}, description = "Never removed, even with prune on." },
      archiveDate = { type = types.str, default = "",
        description = "Pin every package to one Arch Linux Archive date (YYYY-MM-DD); \"\" for the live mirrors." },
      repos = { type = types.attrs, default = {}, description = "Extra pacman repositories (name -> servers/include/fingerprints), converged before packages." },
      stateDir = { type = types.path, default = "/var/lib/arch-lua", description = "Generations and backups." },
      runDir = { type = types.path, default = "/run/arch-lua", description = "Lock and staging." },
      generationLimit = { type = types.int, default = 10, description = "Generations to keep." },
    },

    niri = {
      enable = { type = types.bool, default = true, description = "niri session: packages, config files, portal." },
      terminal = { type = types.str, default = "kitty", description = "Terminal spawned by Mod+Return." },
      browser = { type = types.str, default = "helium", description = "Browser spawned by Mod+B." },
      altBrowser = { type = types.str, default = "zen-browser", description = "Second browser, Mod+Shift+B." },
      fileManager = { type = types.str, default = "kitty -e superfile", description = "File manager spawned by Mod+E." },
      keyboard = { type = types.str, default = "", description = "xkb layout; empty keeps the system default (localectl)." },
      modifier = { type = types.enum({ "Mod", "Super", "Alt" }), default = "Mod", description = "niri Mod key." },
      gaps = { type = types.int, default = 8, description = "Gaps between windows." },
      termFont = { type = types.str, default = "JetBrainsMono Nerd Font", description = "Terminal font." },

      -- display: the panel niri should configure explicitly
      output = { type = types.str, default = "eDP-1", description = "Connector name, see `niri msg outputs`." },
      outputMode = { type = types.str, default = "1920x1080@060.049", description = "Mode string as niri reports it." },
      outputScale = { type = types.float, default = 1.2, description = "Output scale factor." },

      -- noctalia owns the wallpaper and the notification daemon here, so
      -- nothing in autostart draws a background
      noctalia = { type = types.bool, default = true, description = "Run noctalia as the shell (panels, wallpaper, OSD)." },
      scripts = { type = types.str, default = "/home/brahyan/.scripts", description = "Directory of helper scripts referenced by keybinds." },
      cursorTheme = { type = types.str, default = "catppuccin-mocha-dark-cursors", description = "XCursor theme." },
      cursorSize = { type = types.int, default = 18, description = "XCursor size." },
      blur = { type = types.bool, default = true, description = "Blur under wofi/waybar and floating windows." },
      extraConfig = { type = types.lines, default = "", description = "Appended to misc.kdl." },
      configSubdir = { type = types.str, default = "cfg", description = "Where the included .kdl files live, relative to ~/.config/niri." },
    },

    shell = {
      enable = { type = types.bool, default = true, description = "zsh + CLI tooling." },
      defaultShell = { type = types.str, default = "/bin/zsh", description = "Login shell for the primary user." },
    },

    audio = {
      enable = { type = types.bool, default = true, description = "pipewire, wireplumber, easyeffects, mpd stack." },
    },

    gaming = {
      enable = { type = types.bool, default = true, description = "steam, gamescope, wine, minecraft launchers." },
    },

    dev = {
      enable = { type = types.bool, default = true, description = "Toolchains: C/C++, rust, go, node, python, jvm, dotnet, lua." },
    },

    media = {
      enable = { type = types.bool, default = true, description = "mpv, vlc, obs, krita, imagemagick, yt-dlp." },
    },

    web = {
      enable = { type = types.bool, default = false, description = "Local web stack: nginx, php, apache." },
    },

    files = { type = types.attrsOf(types.attrs), default = {}, description = "files.\"/etc/foo\" = { text, mode, owner, group }." },
    users = {
      users = { type = types.attrsOf(types.attrs), default = {}, description = "users.users.NAME = { groups, shell, comment }." },
      groups = { type = types.attrsOf(types.attrs), default = {}, description = "Extra groups." },
      primary = { type = types.str, default = "brahyan", description = "The human account: owns $HOME configs, joins wheel." },
    },
    systemd = {
      services = { type = types.attrsOf(types.attrs), default = {}, description = "systemd.services.NAME = { enable = true }." },
      user = { services = { type = types.attrsOf(types.attrs), default = {} } },
    },
  },

  config = {
    archLua = {
      packages = {
        "base", "base-devel", "linux-zen", "linux-zen-headers", "linux-firmware",
        "linux-firmware-amd", "intel-ucode", "mkinitcpio", "limine", "efibootmgr",
        "networkmanager", "sudo", "git", "pacman-contrib", "reflector",
        "man-db", "bash-completion", "less", "which", "zsh",
      },
    },

    users = {
      groups = { wheel = {}, video = {}, audio = {}, input = {}, docker = {} },
    },

    systemd = {
      services = {
        ["NetworkManager.service"] = { enable = true },
        ["fstrim.timer"] = { enable = true },
        ["reflector.timer"] = { enable = true },
      },
    },
  },

  assertions = {
    {
      assertion = function(cfg) return cfg.users.users[cfg.users.primary] ~= nil end,
      message = "users.primary names an account that users.users does not declare",
    },
    {
      assertion = function(cfg)
        if not cfg.archLua.prune then return true end
        return #cfg.archLua.packages > 0
      end,
      message = "archLua.prune is on with an empty package list: that removes every explicit package",
    },
  },
}
