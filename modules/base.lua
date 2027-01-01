-- modules/base.lua -- the foundation every host imports.
--
-- Declares the option surface (packages, repos, files, users, systemd) and a
-- small baseline config. Nothing here installs anything by itself: the host
-- and the other modules add to these lists, and `arch-lua plan` shows what
-- that would do to the machine.
--
-- This file is the starting point copied into a real profile: `arch-lua init`
-- generates the same surface, so keep the two in step.

return {
  options = {
    archLua = {
      hostName = {
        type = types.str,
        description = "Machine name. Must match the host entry in flake-or-init.lua.",
      },
      packages = {
        type = types.listOf(types.package),
        default = {},
        description = "Packages installed explicitly with pacman. Merges across modules.",
      },
      aurPackages = {
        type = types.listOf(types.package),
        default = {},
        description = "Packages built from the AUR (unsandboxed: not reproducible).",
      },
      allowAur = {
        type = types.bool,
        default = true,
        description = "Set to false to make a non-empty aurPackages list an evaluation error.",
      },
      prune = {
        type = types.bool,
        default = false,
        description = "Remove explicit packages that are not declared. Additive by default.",
      },
      stateDir = {
        type = types.path,
        default = "/var/lib/arch-lua",
        description = "Where generations and backups live on the target machine.",
      },
      runDir = {
        type = types.path,
        default = "/run/arch-lua",
        description = "Ephemeral lock and staging area used during apply.",
      },
      aurHelper = {
        type = types.str,
        default = "paru",
        description = "Command used to build archLua.aurPackages (paru, yay, ...).",
      },
      keepPackages = {
        type = types.listOf(types.package),
        default = {},
        description = "Packages never removed, even when prune is on.",
      },
      archiveDate = {
        type = types.str,
        default = "",
        description = "Pin every package to one Arch Linux Archive date (YYYY-MM-DD). "
          .. "Empty means the live mirrors.",
      },
      repos = {
        type = types.attrs,
        default = {},
        description = "Extra pacman repositories: repos.NAME = { servers = {...}, "
          .. "include = ..., fingerprints = {...} }.",
      },
      generationLimit = {
        type = types.int,
        default = 10,
        description = "How many generations to keep before garbage collecting.",
      },
    },

    files = {
      type = types.attrsOf(types.attrs),
      default = {},
      description = "Managed files: files.\"/etc/foo\" = { text = ..., mode, owner, group }.",
    },

    users = {
      users = {
        type = types.attrsOf(types.attrs),
        default = {},
        description = "users.users.NAME = { groups = {...}, shell = ..., comment = ... }.",
      },
      groups = {
        type = types.attrsOf(types.attrs),
        default = {},
        description = "users.groups.NAME = {} for extra groups.",
      },
    },

    systemd = {
      services = {
        type = types.attrsOf(types.attrs),
        default = {},
        description = "systemd.services.NAME = { enable = true, ... }.",
      },
      user = {
        services = {
          type = types.attrsOf(types.attrs),
          default = {},
          description = "systemd.user.services.NAME = { enable = true, ... }.",
        },
      },
    },
  },

  config = {
    -- A deliberately small baseline; hosts add to it.
    archLua = {
      packages = {
        "base",
        "linux",
        "linux-firmware",
        "systemd",
        "sudo",
        "git",
        "vim",
        "openssh",
        "man-db",
      },
    },

    users = {
      groups = {
        wheel = {},
        video = {},
        audio = {},
      },
    },
  },

  assertions = {
    {
      -- The Lua tax in action: cross-option logic must be a thunk, because
      -- nothing is resolved while modules are loading.
      assertion = function(cfg)
        local usesWheel = false
        for _, user in pairs(cfg.users.users) do
          for _, group in ipairs(user.groups or {}) do
            if group == "wheel" then usesWheel = true end
          end
        end
        if not usesWheel then return true end
        for _, pkg in ipairs(cfg.archLua.packages) do
          if pkg == "sudo" then return true end
        end
        return false
      end,
      message = "a user is in the 'wheel' group but 'sudo' is not in archLua.packages",
    },
    {
      assertion = function(cfg)
        return not (cfg.archLua.prune and #cfg.archLua.packages == 0)
      end,
      message = "archLua.prune is on with an empty package list: that would remove every explicit package",
    },
  },
}
