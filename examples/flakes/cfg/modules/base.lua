-- modules/base.lua -- the option surface of this profile.
--
-- The options the *input* declares (audio.*, dev.*) are declared by the input's
-- own modules; this file declares the things every profile needs, including the
-- `services` tree, which is why the input can set `services.pipewire`.

local Services = require("lib.services")

return {
  options = {
    archLua = {
      hostName = { type = types.str, description = "this machine's name." },
      packages = { type = types.listOf(types.package), default = {}, description = "pacman packages." },
      aurPackages = { type = types.listOf(types.package), default = {}, description = "AUR packages." },
      allowAur = { type = types.bool, default = true, description = "build AUR packages at all." },
      prune = { type = types.bool, default = false, description = "remove undeclared packages." },
      stateDir = { type = types.path, default = "/var/lib/arch-lua", description = "generations, backups." },
      runDir = { type = types.path, default = "/run/arch-lua", description = "the apply lock." },
      aurHelper = { type = types.str, default = "paru", description = "AUR helper to drive." },
      keepPackages = { type = types.listOf(types.package), default = {}, description = "never removed by prune." },
      archiveDate = { type = types.str, default = "",
        description = "Pin every package to one Arch Linux Archive date (YYYY-MM-DD); \"\" for the live mirrors." },
    },
    files = { type = types.attrsOf(types.attrs), default = {}, description = "path -> { text, mode, owner, group }." },
    users = {
      users = { type = types.attrsOf(types.attrs), default = {}, description = "users.users.NAME = { groups, shell, comment }." },
      groups = { type = types.attrsOf(types.attrs), default = {}, description = "groups.NAME = {}." },
    },
    systemd = {
      services = { type = types.attrsOf(types.attrs), default = {}, description = "unit name -> { enable }." },
      user = {
        services = { type = types.attrsOf(types.attrs), default = {}, description = "user units (declared, not enabled)." },
      },
    },
    services = Services.optionDeclarations().services,
  },
}
