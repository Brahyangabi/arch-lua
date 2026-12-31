# Flakes, recreated where it means something

The useful part of `flake.nix` is not Nix-the-language, it is the *interface*:
one small file declares what this repository can build, a lock file pins what
it was built from, and every command takes `path#output`. That interface is
worth keeping. The store behind it is what Arch cannot give us.

| Nix | arch-lua | notes |
|---|---|---|
| `flake.nix` | `flake-or-init.lua` | plain data: `default`, `hosts`, `inputs` |
| outputs | `hosts` | each host is one evaluable profile |
| `flake.lock` | `arch-lua.lock` | one entry per input, digest-pinned |
| `nixos-rebuild switch --flake .#desktop` | `arch-lua plan .#desktop` | `apply` arrives with the reconciler |
| `nix flake show` | `arch-lua flake` | default host, hosts, inputs, lock state |
| `nix flake lock` | `arch-lua lock` | rewrites the lock from `inputs` |
| `inputs.nixpkgs.url` | `inputs.archArchive` | Arch has no package set to fetch |

## Selecting a host

```sh
arch-lua plan                # default host, repo found above the cwd
arch-lua plan .#desktop      # host "desktop" from the repo in .
arch-lua plan /srv/cfg#web   # absolute path
arch-lua plan ../cfg         # that repo's default host
```

`--host NAME` still works, and asking for two different hosts at once is an
error rather than a guess:

```
$ arch-lua plan .#desktop --host laptop
arch-lua: two different hosts were requested: 'desktop' (from the flake
reference) and 'laptop' (from --host)
```

## Inputs, and what "pinned" can honestly mean

A flake locks inputs by content hash (`narHash`) because Nix can fetch and
hash a source tree. Arch has nothing equivalent for packages: pacman is not
content-addressed and the mirrors move. What this project can pin is:

```lua
-- flake-or-init.lua
inputs = {
  archArchive = {
    url = "https://archive.archlinux.org/repos",
    date = "2026-01-01",
  },
}
```

`arch-lua lock` writes the digest of each input *specification*:

```json
{
  "version": 1,
  "inputs": {
    "archArchive": {
      "digest": "sha256:e7dcb85e...",
      "spec": { "url": "https://archive.archlinux.org/repos", "date": "2026-01-01" }
    }
  }
}
```

So today the lock defends against silent drift: change an input and `plan`
tells you before it means anything.

```
$ arch-lua plan
warning: arch-lua.lock is stale: archArchive (spec changed)
  run: arch-lua lock
```

When input fetching lands, each entry gains a `resolved` field with a content
digest and the format does not need to change. Until then, claiming more would
be lying about reproducibility, so the format says `digest`, not `narHash`.

## Bootstrapping

```sh
arch-lua init                 # profile in . for this machine's hostname
arch-lua init ~/cfg --host laptop --from-system
```

`init` writes a profile that evaluates, plans and passes its own assertions on
the first run: entry file, host, `modules/base.lua`, a sway module with a
rendered `/etc/sway/config`, `secrets/` with its own `.gitignore`, and a fresh
`arch-lua.lock`. Nothing outside the target directory is touched and nothing
needs root.

`--from-system` seeds `archLua.packages` from `pacman -Qqen` and
`archLua.aurPackages` from `pacman -Qqem` (base packages are skipped, since
`modules/base.lua` already declares them), plus the invoking user. Without
pacman it degrades to a note and an empty list instead of failing.
