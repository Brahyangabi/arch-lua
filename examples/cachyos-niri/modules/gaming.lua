-- modules/gaming.lua -- steam, the compositor's game mode, and the two
-- minecraft launchers this machine actually uses.

return {
  config = {
    archLua = {
      packages = lib.mkIf(function(cfg) return cfg.gaming.enable end, {
        "steam", "steam-devices", "gamescope", "gamemode", "mangohud",
        "lib32-mesa", "lib32-vulkan-intel", "lib32-vulkan-radeon",
        "lib32-libglvnd", "lib32-gcc-libs", "vulkan-icd-loader",
        -- not "dxvk": nothing in the repos is named that, only packages that
        -- *provide* it (chaotic-aur's dxvk-async-git / dxvk-mingw-git), so
        -- naming it here makes pacman install an arbitrary variant after a
        -- provider prompt
        "wine", "winetricks", "vkd3d",
        "ntsync-autoload", "v4l2loopback-dkms", "v4l2loopback-utils",
        "droidcam-obs-plugin",
      }),

      -- launchers and tools that only exist on the AUR
      -- only things this machine actually has; a launcher you built yourself
      -- from ~/potatoLauncher is *not* a package and must not be declared here
      aurPackages = lib.mkIf(function(cfg) return cfg.gaming.enable end, {
        "sklauncher-bin", "equicord",
      }),
    },
  },
}
