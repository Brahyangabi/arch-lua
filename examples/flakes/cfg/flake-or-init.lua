-- flake-or-init.lua -- what this profile is, and where its inputs come from.
--
-- `shared` is an ordinary directory next to this one, reached with `path:`.
-- Point it at a repository instead and the rest of the profile does not change:
--
--   shared = { url = "github:brahyangabi/cfg-shared", rev = "main" }
--   shared = { url = "git+https://git.example.com/cfg-shared.git", rev = "v1.2.0" }
--
-- `arch-lua lock` resolves and fetches it; the lock records both the
-- specification and the bytes that came back.

return {
  default = "workstation",

  hosts = {
    workstation = "hosts/workstation.lua",
  },

  inputs = {
    shared = { url = "path:../shared" },

    -- Not a source tree: an Arch mirror is pinned by its specification only,
    -- and the lock says so instead of pretending it has a content digest.
    arch = { url = "https://archive.archlinux.org/repos", date = "2026-12-01" },
  },
}
