-- services.zram -- compressed RAM as swap, via zram-generator.
--
-- The unit is *generated* at boot by the generator, so there is nothing to
-- enable: the package plus one config file is the whole service.

local types = require("lib.types")

return {
  name = "zram",
  summary = "zram swap enabled at boot (zram-generator config in /etc/systemd).",

  options = {
    size = { type = types.str, default = "ram / 2", description = "zram-size= value." },
    algorithm = { type = types.str, default = "zstd", description = "compression-algorithm= value." },
  },

  packages = { "zram-generator" },

  files = function(v)
    return {
      ["/etc/systemd/zram-generator.conf"] = {
        text = table.concat({
          "# Written by arch-lua (services.zram).",
          "[zram0]",
          "zram-size = " .. v.size,
          "compression-algorithm = " .. v.algorithm,
        }, "\n") .. "\n",
        mode = "0644",
      },
    }
  end,

  warnings = { "takes effect on the next boot: the zram device is created by a generator, "
    .. "not by an enabled unit. Check with `zramctl` after rebooting." },
}
