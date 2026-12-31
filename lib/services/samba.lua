-- services.samba -- SMB file sharing.
--
-- The package ships /etc/samba/smb.conf.default and *not* smb.conf, so this is
-- one of the few server configs arch-lua can honestly write: smbd has nothing
-- to read until someone creates /etc/samba/smb.conf.

local types = require("lib.types")

-- No submodule type exists for `attrsOf(attrs)`, so the sub-keys are checked
-- here rather than by the option tree: a share without a path is a mistake, and
-- it should say so instead of rendering `path = nil` into smb.conf.
local function shareText(name, s)
  if type(s) ~= "table" then
    error("arch-lua: services.samba.shares." .. name .. " must be a table, got " .. type(s), 0)
  end
  if s.path == nil then
    error("arch-lua: services.samba.shares." .. name .. " has no 'path'", 0)
  end
  local out = { "", "[" .. name .. "]", "   path = " .. tostring(s.path) }
  if s.comment ~= nil and s.comment ~= "" then out[#out + 1] = "   comment = " .. s.comment end
  out[#out + 1] = "   browseable = yes"
  out[#out + 1] = "   read only = " .. (s.readOnly and "yes" or "no")
  out[#out + 1] = "   guest ok = " .. (s.guestOk and "yes" or "no")
  local users = s.users or {}
  if #users > 0 then out[#out + 1] = "   valid users = " .. table.concat(users, " ") end
  return out
end

return {
  name = "samba",
  summary = "Samba: smbd enabled, /etc/samba/smb.conf written from `workgroup` and `shares`.",

  options = {
    workgroup = { type = types.str, default = "WORKGROUP", description = "Windows workgroup name." },
    shares = {
      type = types.attrsOf(types.attrs), default = {},
      description = "shares.NAME = { path, readOnly, guestOk, comment, users }.",
    },
  },

  packages = { "samba" },
  units = { "smb.service" },

  files = function(v)
    local lines = {
      "# Written by arch-lua (services.samba). Change the profile, not this file.",
      "[global]",
      "   workgroup = " .. v.workgroup,
      "   server string = %h",
      "   server min protocol = SMB2",
      "   log file = /var/log/samba/log.%m",
      "   logging = file",
      "   map to guest = bad user",
    }
    local names = {}
    for name in pairs(v.shares) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do
      for _, line in ipairs(shareText(name, v.shares[name])) do lines[#lines + 1] = line end
    end
    return {
      ["/etc/samba/smb.conf"] = { text = table.concat(lines, "\n") .. "\n", mode = "0644" },
    }
  end,

  warnings = function(v)
    local out = {
      "SMB passwords are not the Unix ones: create each account once with "
      .. "`smbpasswd -a <user>` (and `smbpasswd -e <user>` to enable it).",
      "check the generated file with `testparm -s` before relying on it.",
    }
    local n = 0
    for _ in pairs(v.shares) do n = n + 1 end
    if n == 0 then
      out[#out + 1] = "with no `shares`, smbd runs with no share at all."
    end
    return out
  end,
}
