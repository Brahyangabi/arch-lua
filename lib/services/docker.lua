-- services.docker -- the daemon via socket activation, plus the group.
--
-- docker.socket rather than docker.service: the socket starts the daemon on
-- first use, which is what Arch's wiki recommends and what keeps boot cheap on
-- a machine that only occasionally runs containers.

local Services = require("lib.services")
local types = require("lib.types")

return {
  name = "docker",
  summary = "Docker: docker.socket enabled, docker group, members added to it.",

  options = {
    users = {
      type = types.listOf(types.str), default = {},
      description = "Users to add to the docker group.",
    },
  },

  packages = { "docker" },
  units = { "docker.socket" },
  groups = { docker = {} },
  users = function(v) return Services.groupMembers("docker", v.users) end,

  warnings = function(v)
    if #v.users > 0 then
      return { "the docker group is root-equivalent: any member can read and write the "
        .. "host filesystem through a container, without a password." }
    end
    return {}
  end,
}
