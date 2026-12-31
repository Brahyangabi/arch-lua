-- services.networkmanager -- the desktop default: NetworkManager, enabled.

return {
  name = "networkmanager",
  summary = "NetworkManager enabled (wifi, ethernet, VPN plugins as you install them).",

  packages = { "networkmanager" },
  units = { "NetworkManager.service" },

  warnings = { "run one network manager: if systemd-networkd or iwd is enabled as well, "
    .. "they will fight over the same interfaces." },
}
