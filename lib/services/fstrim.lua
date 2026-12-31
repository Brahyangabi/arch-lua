-- services.fstrim -- weekly TRIM for SSDs. No package: util-linux is base.

return {
  name = "fstrim",
  summary = "fstrim.timer enabled: weekly TRIM on filesystems that support it.",

  units = { "fstrim.timer" },
}
