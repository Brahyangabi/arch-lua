-- services.cups -- printing, socket activated, with the group that may
-- administer printers.

local Services = require("lib.services")
local types = require("lib.types")

return {
  name = "cups",
  summary = "CUPS: cups.socket enabled, lpadmin group, admins added to it.",

  options = {
    users = {
      type = types.listOf(types.str), default = {},
      description = "Users to add to the lpadmin group (may add and remove printers).",
    },
  },

  packages = { "cups" },
  units = { "cups.socket" },
  groups = { lpadmin = {} },
  users = function(v) return Services.groupMembers("lpadmin", v.users) end,
}
