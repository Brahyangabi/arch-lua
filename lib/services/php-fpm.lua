-- services.php-fpm -- the FastCGI process manager nginx and httpd both talk to.

return {
  name = "php-fpm",
  summary = "php-fpm enabled (FastCGI on a unix socket in /run/php-fpm).",

  packages = { "php-fpm" },
  units = { "php-fpm.service" },

  warnings = { "php.ini and conf.d live in /etc/php (package-owned); the pool config is "
    .. "/etc/php/php-fpm.d/www.conf. A web server still has to be told to use the socket." },
}
