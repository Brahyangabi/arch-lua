-- modules/repos.lua -- pacman repositories beyond [core] and [extra].
--
-- `qimgv-git`, `zen-browser-bin` and `helium-browser-bin` (modules/media.lua)
-- are AUR builds that chaotic-aur already builds. Declaring the repo here is
-- what turns those three from "paru compiles them" into "pacman installs
-- them", and a fresh install gets the repo back without a wiki page.
--
-- `noctalia` is *not* one of them: it is in [extra]. Nothing in this profile
-- needs a third-party repo except those three packages.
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
