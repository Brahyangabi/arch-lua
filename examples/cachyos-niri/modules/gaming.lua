-- modules/gaming.lua -- steam, the compositor's game mode, and the two
-- minecraft launchers this machine actually uses.

return {
  config = {
    archLua = {
      packages = lib.mkIf(function(cfg) return cfg.gaming.enable end, {
        "steam", "steam-devices", "gamescope", "gamemode", "mangohud",
        "lib32-mesa", "lib32-vulkan-intel", "lib32-vulkan-radeon",
        "lib32-libglvnd", "lib32-gcc-libs", "vulkan-icd-loader",
        "wine", "winetricks", "vkd3d", "dxvk",
        "ntsync-autoload", "v4l2loopback-dkms", "v4l2loopback-utils",
        "droidcam-obs-plugin",
      }),

      -- launchers and tools that only exist on the AUR
      aurPackages = lib.mkIf(function(cfg) return cfg.gaming.enable end, {
        "sklauncher-bin", "potato-launcher", "equicord",
      }),
    },
  },
}
