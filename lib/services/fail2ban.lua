-- services.fail2ban -- bans repeated authentication failures.

local types = require("lib.types")

return {
  name = "fail2ban",
  summary = "fail2ban enabled, with a jail.d drop-in enabling the jails you list.",

  options = {
    jails = {
      type = types.listOf(types.str), default = { "sshd" },
      description = "Jail names to enable, e.g. sshd. Empty enables none.",
    },
    bantime = { type = types.str, default = "1h", description = "[DEFAULT] bantime." },
    findtime = { type = types.str, default = "10m", description = "[DEFAULT] findtime." },
    maxretry = { type = types.int, default = 5, description = "[DEFAULT] maxretry." },
    backend = {
      type = types.str, default = "systemd",
      description = "Log backend for every jail: systemd reads the journal, auto reads files.",
    },
  },

  packages = { "fail2ban" },
  units = { "fail2ban.service" },

  files = function(v)
    local lines = {
      "# Written by arch-lua (services.fail2ban). Change the profile, not this file.",
      "[DEFAULT]",
      "bantime = " .. v.bantime,
      "findtime = " .. v.findtime,
      "maxretry = " .. v.maxretry,
      "ignoreip = 127.0.0.1/8 ::1",
    }
    for _, jail in ipairs(v.jails) do
      lines[#lines + 1] = ""
      lines[#lines + 1] = "[" .. jail .. "]"
      lines[#lines + 1] = "enabled = true"
      lines[#lines + 1] = "backend = " .. v.backend
    end
    return {
      ["/etc/fail2ban/jail.d/arch-lua.local"] = {
        text = table.concat(lines, "\n") .. "\n", mode = "0644",
      },
    }
  end,

  warnings = function(v)
    local out = { "a ban is live state, not a file: check it with `fail2ban-client status "
      .. (v.jails[1] or "sshd") .. "`, and make sure your own address cannot be banned "
      .. "(ignoreip above covers only this machine)." }
    if v.backend == "auto" then
      out[#out + 1] = "backend = auto reads log files: the jail needs a logpath, which this "
        .. "service does not set."
    end
    out[#out + 1] = "fail2ban bans by blocking the port with iptables by default; if this "
      .. "machine runs nftables only, set `banaction = nftables-multiport` in /etc/fail2ban/jail.local."
    return out
  end,
}
