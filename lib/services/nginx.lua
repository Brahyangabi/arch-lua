-- services.nginx -- enabled, with an optional drop-in.
--
-- Arch's nginx.conf includes /etc/nginx/conf.d/*.conf, so a vhost or a
-- server-level tweak belongs there and the shipped config stays untouched.

local types = require("lib.types")

return {
  name = "nginx",
  summary = "nginx enabled; optional extra config in /etc/nginx/conf.d/arch-lua.conf.",

  options = {
    extraConfig = {
      type = types.lines, default = "",
      description = "Server blocks or directives, included after the shipped config.",
    },
  },

  packages = { "nginx" },
  units = { "nginx.service" },

  files = function(v)
    if v.extraConfig == "" then return {} end
    return {
      ["/etc/nginx/conf.d/arch-lua.conf"] = {
        text = "# arch-lua: services.nginx\n" .. v.extraConfig, mode = "0644",
      },
    }
  end,

  warnings = function(v)
    if v.extraConfig == "" then
      return { "with no extraConfig, nginx serves the Arch default page from /usr/share/nginx/html." }
    end
    return { "test a change before it reaches a reload cycle: `nginx -t -c /etc/nginx/nginx.conf`." }
  end,
}
