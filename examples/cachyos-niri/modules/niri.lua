-- modules/niri.lua -- the compositor, its helper daemons, and the config.
--
-- niri reads ~/.config/niri/config.kdl, which includes the nine *.kdl files
-- below. Each is a template in modules/files/niri/, rendered from the options
-- in modules/base.lua, so the config cannot drift from the options that
-- describe it.
--
-- This is the one module that writes into a home directory, so it is the one
-- module that has to know the user's name. If your account is not "brahyan",
-- change the two constants below (hosts are per-machine anyway).

local USER = "brahyan"
local HOME = "/home/" .. USER
-- where the kdl files live inside ~/.config/niri: "" for niri/*.kdl,
-- "cfg" if your config is niri/cfg/*.kdl (niri includes are relative, so the
-- templates do not care)
local SUBDIR = ""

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
  return {
    text = render,
    mode = "0644",
    owner = USER,
    group = USER,
  }
end

local KDL = {
  ["config.kdl"] = config,
  ["input.kdl"] = input,
  ["keybinds.kdl"] = keybinds,
  ["layout.kdl"] = layout,
  ["display.kdl"] = display,
  ["animation.kdl"] = animation,
  ["autostart.kdl"] = autostart,
  ["rules.kdl"] = rules,
  ["theme.kdl"] = theme,
  ["misc.kdl"] = misc,
}

local files = {}
for name, render in pairs(KDL) do
  -- per-file mkIf: the whole attrset cannot be conditional, its entries can
  local prefix = SUBDIR == "" and "" or (SUBDIR .. "/")
  files[HOME .. "/.config/niri/" .. prefix .. name] = lib.mkIf(
    function(cfg) return cfg.niri.enable end, managed(render))
end

return {
  config = {
    archLua = {
      packages = lib.mkIf(function(cfg) return cfg.niri.enable end, {
        "niri", "xwayland-satellite", "xorg-xwayland",
        -- CachyOS mirrors chaotic-aur, so these AUR packages arrive through
        -- pacman: they belong in `packages`, not `aurPackages`
        "noctalia", "oniri",
        "seatd", "polkit", "xdg-desktop-portal-gnome", "xdg-desktop-portal-gtk",
        -- noctalia for its widgets; the bar and launcher stay waybar + wofi
        "waybar", "wofi", "mako", "wl-clipboard", "grim", "slurp", "satty",
        "cliphist", "brightnessctl", "playerctl", "gammastep", "swayidle",
        "wlr-randr", "ydotool", "wmctrl", "hyprlock", "qt5-wayland", "qt6-wayland",
      }),

      aurPackages = lib.mkIf(function(cfg) return cfg.niri.enable end, {

      }),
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
