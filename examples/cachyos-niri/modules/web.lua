-- modules/web.lua -- a local web stack, off by default.
--
-- Turn it on per host with `web.enable = true`. Importing the module is free;
-- the packages only appear when the option is set.

return {
  config = {
    archLua = {
      packages = lib.mkIf(function(cfg) return cfg.web.enable end, {
        "nginx", "php", "php-apache", "apache", "mariadb", "mariadb-clients",
        "certbot", "certbot-nginx",
      }),
    },

    systemd = {
      services = {
        ["nginx.service"] = lib.mkIf(function(cfg) return cfg.web.enable end,
          { enable = true }),
      },
    },
  },
}
