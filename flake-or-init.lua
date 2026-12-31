-- flake-or-init.lua -- entry point: which hosts exist, which one is default.
--
-- This is the only file arch-lua insists on finding. It is plain data, so a
-- bootstrap script can read it without evaluating any host.
--
-- (The NixOS-style name is kept on purpose: it plays the role of `flake.nix`.)

return {
  default = "desktop",

  hosts = {
    desktop = "hosts/desktop.lua",
  },

  -- Reserved for a later milestone: pinned inputs (Arch Linux Archive date,
  -- AUR helper, package version lock) so a rebuild can reproduce a generation.
  inputs = {},
}
