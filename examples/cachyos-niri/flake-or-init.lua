-- flake-or-init.lua -- hosts available in this profile.
--
--   arch-lua plan                 the default host
--   arch-lua plan .#cachyos       this host explicitly
--   arch-lua host                 list them

return {
  default = "cachyos",

  hosts = {
    ["cachyos"] = "hosts/cachyos.lua",
  },

  -- Pinned by `arch-lua lock`; the Arch Linux Archive date is the only honest
  -- way to approach a reproducible package set on a rolling release.
  inputs = {},
}
