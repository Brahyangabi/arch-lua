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

  -- Pinned source trees (`arch-lua lock` writes the resolved commits here).
  -- Packages are pinned separately: archLua.archiveDate in a host, see
  -- modules/base.lua.
  inputs = {},
}
