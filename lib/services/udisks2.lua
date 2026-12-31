-- services.udisks2 -- the daemon behind automounting USB sticks and
-- `udisksctl`, which file managers talk to.

return {
  name = "udisks2",
  summary = "udisks2 enabled: removable media, `udisksctl`, and what file managers use.",

  packages = { "udisks2" },
  units = { "udisks2.service" },

  warnings = { "mounting, unmounting and powering off removable devices is then allowed for "
    .. "the logged-in session; for anything beyond that, a polkit rule is the right tool, "
    .. "and arch-lua does not write polkit rules." },
}
