-- services.libvirtd -- virtual machines through libvirt.

local Services = require("lib.services")
local types = require("lib.types")

return {
  name = "libvirtd",
  summary = "libvirtd enabled; libvirt group, members added; qemu optional.",

  options = {
    qemu = {
      type = types.bool, default = true,
      description = "Install qemu-desktop (the user-mode VM backend virt-manager drives).",
    },
    users = {
      type = types.listOf(types.str), default = {},
      description = "Users to add to the libvirt group (manage VMs without a password).",
    },
  },

  packages = function(v)
    local out = { "libvirt" }
    if v.qemu then out[#out + 1] = "qemu-desktop" end
    return out
  end,
  units = { "libvirtd.service" },
  groups = { libvirt = {} },
  users = function(v) return Services.groupMembers("libvirt", v.users) end,

  warnings = { "virtual machines need hardware virtualisation (VT-x/AMD-V) enabled in firmware, "
    .. "and virt-manager is a separate package. Without a network defined, VMs get no "
    .. "connectivity: `virsh net-define/default/start`." },
}
