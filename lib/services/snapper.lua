-- services.snapper -- btrfs snapshots on a timer.

local types = require("lib.types")

return {
  name = "snapper",
  summary = "snapper timeline and cleanup timers enabled for one configuration.",

  options = {
    config = {
      type = types.str, default = "root",
      description = "Snapper configuration name (created by `snapper -c NAME create-config`).",
    },
  },

  packages = { "snapper" },
  units = { "snapper-timeline.timer", "snapper-cleanup.timer" },

  warnings = function(v)
    return {
      "the timers do nothing until the configuration exists: "
      .. "`snapper -c " .. v.config .. " create-config /`.",
      "snapper also drives its timeline from cron if a cron daemon is running; with both "
      .. "cronie and these timers enabled, snapshots are taken twice as often as you think.",
      "snapshots are only as good as the disk they sit on: / and its .snapshots subvolume "
      .. "must be the same btrfs filesystem.",
    }
  end,
}
