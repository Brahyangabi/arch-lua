-- input:shared/modules/dev.lua -- the toolchain every machine gets.
--
-- Two things worth copying from this file: the option list is part of the
-- input (so a host configures it like any other option), and the rendered file
-- is a function of the *resolved* config, not of this module's own values.

return {
  options = {
    dev = {
      enable = {
        type = types.bool, default = true,
        description = "the editor and the command-line tools.",
      },
      languages = {
        type = types.listOf(types.str), default = { "lua", "rust" },
        description = "toolchains to install: lua, rust, go, python, zig, c, java, dotnet.",
      },
      extraPackages = {
        type = types.listOf(types.package), default = {},
        description = "anything else this machine needs.",
      },
    },
  },

  config = {
    archLua = {
      packages = lib.mkIf(function(cfg) return cfg.dev.enable end, {
        "git", "neovim", "ripgrep", "fd", "jq", "tree",
      }),
    },

    files = {
      ["/etc/dev-languages.conf"] = lib.mkIf(function(cfg) return cfg.dev.enable end, {
        text = function(cfg)
          return table.concat({
            "# Written by arch-lua, from input:shared/modules/dev.lua.",
            "LANGUAGES=" .. table.concat(cfg.dev.languages, " "),
            "EDITOR=" .. (cfg.dev.enable and "nvim" or ""),
          }, "\n") .. "\n"
        end,
        mode = "0644",
      }),
    },
  },
}
