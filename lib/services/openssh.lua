-- services.openssh -- sshd, configured through one drop-in.
--
-- Arch ships /etc/ssh/sshd_config with `Include /etc/ssh/sshd_config.d/*.conf`
-- at the top, so the shipped file stays exactly as pacman installed it and
-- everything arch-lua wants lives in a file of its own. That is the difference
-- between "my profile configures sshd" and "my profile owns sshd".

local types = require("lib.types")

return {
  name = "openssh",
  summary = "sshd enabled, its settings in a drop-in (the shipped sshd_config is untouched).",

  options = {
    port = { type = types.port, default = 22, description = "Port sshd listens on." },
    permitRootLogin = {
      type = types.enum({ "yes", "no", "prohibit-password", "forced-commands-only" }),
      default = "no",
      description = "sshd_config PermitRootLogin.",
    },
    passwordAuthentication = {
      type = types.bool, default = false,
      description = "Allow password logins; keys only by default.",
    },
    extraConfig = {
      type = types.lines, default = "",
      description = "Appended to the drop-in verbatim.",
    },
  },

  packages = { "openssh" },
  units = { "sshd.service" },

  files = function(v)
    local lines = {
      "# Written by arch-lua (services.openssh). Change the profile, not this file.",
      "Port " .. tostring(v.port),
      "PermitRootLogin " .. v.permitRootLogin,
      "PasswordAuthentication " .. (v.passwordAuthentication and "yes" or "no"),
    }
    if v.extraConfig ~= "" then lines[#lines + 1] = v.extraConfig end
    return {
      ["/etc/ssh/sshd_config.d/50-arch-lua.conf"] = {
        text = table.concat(lines, "\n") .. "\n",
        mode = "0600",
      },
    }
  end,

  warnings = function(v)
    local out = {}
    if not v.passwordAuthentication then
      out[#out + 1] = "PasswordAuthentication is off: sshd refuses every login until an "
        .. "authorized_keys file exists for that user."
    end
    if v.port ~= 22 then
      out[#out + 1] = string.format(
        "sshd listens on %s, not 22: open that port if a firewall is running.",
        tostring(v.port))
    end
    return out
  end,
}
