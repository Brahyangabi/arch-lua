-- services.keyd -- key remapping that works on X11, Wayland and the console.
--
-- Config files live in /etc/keyd (created by the package, not pacman-owned), and
-- every one of them must start with an [ids] section. This writes default.conf
-- only when you say what should be in it: a device id may appear in one file
-- only, so inventing one would collide with your own.

local types = require("lib.types")

return {
  name = "keyd",
  summary = "keyd enabled, with /etc/keyd/default.conf written from `config`.",

  options = {
    config = {
      type = types.lines, default = "",
      description = "Contents of /etc/keyd/default.conf, starting with an [ids] section.",
    },
  },

  packages = { "keyd" },
  units = { "keyd.service" },

  files = function(v)
    if v.config == "" then return {} end
    return {
      ["/etc/keyd/default.conf"] = {
        text = "# Written by arch-lua (services.keyd).\n" .. v.config, mode = "0644",
      },
    }
  end,

  warnings = function(v)
    local out = { "check it with `keyd check` before the reload; the panic sequence is "
      .. "Backspace + Escape + Enter if a mapping makes the keyboard unusable." }
    if v.config == "" then
      out[#out + 1] = "no `config` was given, so /etc/keyd/default.conf is untouched: keyd "
        .. "starts and remaps nothing until that file has an [ids] section."
    end
    return out
  end,
}
