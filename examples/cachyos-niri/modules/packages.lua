-- modules/packages.lua -- the long tail, generated, not hand-written.
--
-- On your machine run:
--
--   arch-lua import-packages            # writes this file from pacman -Qqen/-Qqem
--
-- and it will fill in every explicitly installed package you already have.
-- Keep it for the things that belong to no feature (libraries, one-off tools).
-- Anything that *is* a feature (niri, audio, gaming, dev) belongs in that
-- module instead, so removing the feature removes its packages.
--
-- This starter is a placeholder with the handful of packages that are
-- genuinely cross-cutting. `prune` is off, so a package missing from here is
-- never uninstalled -- it only stops being "declared".

return {
  config = {
    archLua = {
      packages = {
        "curl", "wget", "rsync", "unzip", "zip", "7zip", "unrar", "tar", "xz", "zstd",
        "htop", "btop", "ncdu", "lsof", "strace", "tree", "dos2unix", "jq", "yq",
        "bat", "eza", "fd", "ripgrep", "fzf", "zoxide", "lazygit", "micro", "nvim",
        "tmux", "fastfetch", "figlet", "chafa",
        "xdg-utils", "xdg-user-dirs", "shared-mime-info", "desktop-file-utils",
        "polkit", "upower", "udisks2", "udiskie", "brightnessctl", "playerctl",
        "bluez", "bluez-utils", "bluetui", "gpm", "lm_sensors", "smartmontools",
        "openssh", "wireguard-tools", "tailscale", "ufw", "openvpn",
        "docker", "docker-compose", "containerd", "runc",
        "flatpak", "xdg-desktop-portal", "xdg-desktop-portal-gtk",
        "noto-fonts", "noto-fonts-cjk", "noto-fonts-emoji",
        "terminus-font", "ttf-hack", "ttf-liberation", "adwaita-fonts", "gsfonts",
        "ttf-jetbrains-mono-nerd", "pavucontrol", "zbar", "qrencode",
      },
      aurPackages = {},
    },
  },
}
