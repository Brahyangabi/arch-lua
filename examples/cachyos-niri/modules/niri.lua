-- modules/niri.lua -- the compositor, its helper daemons, and the config.
--
-- Layout on disk, which is how this machine has it:
--
--   ~/.config/niri/config.kdl      the entry file: includes the nine below
--   ~/.config/niri/cfg/*.kdl       one file per concern
--
-- Each file is a template in modules/files/niri/, rendered from the options in
-- modules/base.lua, so the config cannot drift from the options that describe
-- it. The KDL itself is transcribed from the machine's working config: this is
-- a description of what runs, not a fresh opinion.
--
-- This is the one module that writes into a home directory, so it is the one
-- module that has to know the user's name. If your account is not "brahyan",
-- change the two constants below (hosts are per-machine anyway).

local USER = "brahyan"
local HOME = "/home/" .. USER
local SUBDIR = "cfg"   -- "" if your files live in ~/.config/niri/*.kdl

local config = lib.load("files/niri/config.lua")
local input = lib.load("files/niri/input.lua")
local keybinds = lib.load("files/niri/keybinds.lua")
local layout = lib.load("files/niri/layout.lua")
local display = lib.load("files/niri/display.lua")
local animation = lib.load("files/niri/animation.lua")
local autostart = lib.load("files/niri/autostart.lua")
local rules = lib.load("files/niri/rules.lua")
local theme = lib.load("files/niri/theme.lua")
local misc = lib.load("files/niri/misc.lua")

local function managed(render)
  return { text = render, mode = "0644", owner = USER, group = USER }
end

-- the included files
local INCLUDED = {
  ["input.kdl"] = input,
  ["keybinds.kdl"] = keybinds,
  ["layout.kdl"] = layout,
  ["display.kdl"] = display,
  ["animation.kdl"] = animation,
  ["rules.kdl"] = rules,
  ["theme.kdl"] = theme,
  ["autostart.kdl"] = autostart,
  ["misc.kdl"] = misc,
}

local files = {}
local prefix = SUBDIR == "" and "" or (SUBDIR .. "/")

-- the entry file sits next to the directory it includes, not inside it
files[HOME .. "/.config/niri/config.kdl"] = lib.mkIf(
  function(cfg) return cfg.niri.enable end, managed(config))

for name, render in pairs(INCLUDED) do
  files[HOME .. "/.config/niri/" .. prefix .. name] = lib.mkIf(
    function(cfg) return cfg.niri.enable end, managed(render))
end

return {
  config = {
    archLua = {
      packages = lib.mkIf(function(cfg) return cfg.niri.enable end, {
        "niri", "xwayland-satellite", "xorg-xwayland",
        "seatd", "polkit", "xdg-desktop-portal-gnome", "xdg-desktop-portal-gtk",
        -- noctalia is the shell: panels, wallpaper, OSD, notifications
        "waybar", "wofi", "wl-clipboard", "grim", "slurp", "satty",
        "cliphist", "brightnessctl", "playerctl", "gammastep", "swayidle",
        "hyprlock", "wlr-randr", "ydotool", "wmctrl", "qt5-wayland", "qt6-wayland",
        "xdg-desktop-portal", "polkit-gnome", "gnome-keyring", "libsecret",
        -- noctalia is a chaotic-aur build, so it is a pacman package only
        -- because modules/repos.lua declares that repo and apply converges it
        -- before anything is installed. Drop the repo and this line has to
        -- move to aurPackages below.
        "noctalia",
      }),

      aurPackages = lib.mkIf(function(cfg) return cfg.niri.enable end, {}),
    },

    files = files,

    systemd = {
      services = {
        ["seatd.service"] = lib.mkIf(function(cfg) return cfg.niri.enable end,
          { enable = true }),
      },
    },
  },
}
