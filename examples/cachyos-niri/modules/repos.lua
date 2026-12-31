-- modules/repos.lua -- pacman repositories beyond [core] and [extra].
--
-- `noctalia` in modules/niri.lua is a chaotic-aur build. Declaring the repo
-- here is what makes that dependency visible instead of a fact about one
-- machine: `plan` shows the stanza, and a fresh install gets it back.
--
-- The fingerprints are the chaotic-aur master keys, from chaotic-aur/keyring
-- on GitHub (`master-keyids`). Importing a packager's subkey instead would
-- trust that one packager; these two are what the repo is signed with.
--
-- On a machine where chaotic-aur is already configured by hand, plan detects
-- the existing `[chaotic-aur]` section and leaves the file alone -- it only
-- ever writes or removes the block it wrote itself.

return {
  config = {
    archLua = {
      repos = {
        ["chaotic-aur"] = {
          origin = "modules/repos.lua",
          -- the three servers worth using: the CDN, the redirector that picks
          -- one by country, and the mirror in Sao Carlos
          servers = {
            "https://cdn-mirror.chaotic.cx/$repo/$arch",
            "https://geo-mirror.chaotic.cx/$repo/$arch",
            "https://br-mirror.chaotic.cx/$repo/$arch",
          },
          sigLevel = "Required DatabaseOptional",
          fingerprints = {
            "EF925EA60F33D0CB85C44AD13056513887B78AEB",   -- pedrohlc
            "67BF8CA6DA181643C9723B4ED6C9442437365605",   -- tne
          },
          keyserver = "hkps://keyserver.ubuntu.com",
        },
      },
    },
  },
}
