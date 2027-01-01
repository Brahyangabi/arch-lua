# Flakes, recreated where it means something

The useful part of `flake.nix` is not Nix-the-language, it is the *interface*:
one small file declares what this repository can build, a lock file pins what
it was built from, and every command takes `path#output`. That interface is
worth keeping. The store behind it is what Arch cannot give us.

| Nix | arch-lua | notes |
|---|---|---|
| `flake.nix` | `flake-or-init.lua` | plain data: `default`, `hosts`, `inputs` |
| outputs | `hosts` | each host is one evaluable profile |
| `flake.lock` | `arch-lua.lock` | spec digest + fetched commit + tree digest |
| `nixos-rebuild switch --flake .#desktop` | `arch-lua plan .#desktop` | `apply` arrives with the reconciler |
| `nix flake show` | `arch-lua flake` | default host, hosts, inputs, pins |
| `nix flake lock` | `arch-lua lock [--update]` | fetches, resolves, writes `resolved` |
| `inputs.nixpkgs.url` | `inputs.shared` | a source tree, not a package set |

## What a lock does not pin

A lock pins the *inputs*: which commit of `shared` was read, down to a tree
digest. It says nothing about what came out of the Arch mirrors on the day the
machine was built. Those are different promises, and both are needed:

| question | answer | where |
|---|---|---|
| which profile text was evaluated? | a commit, or a tree digest | `arch-lua.lock` |
| which packages were on the machine? | `pacman -Q` at that generation | `generations/NNNN.json` |
| which packages *will* a rebuild get? | the live mirrors, unless pinned | `archLua.archiveDate` |

So `archLua.archiveDate = "2026-11-01"` is the package-level counterpart of the
lock: the lock makes the *description* reproducible, the date makes the
*contents* reproducible (see `docs/apply.md`). Neither replaces the other, and
in Nix terms the lock is closer to `flake.lock`'s nixpkgs commit than
`system.stateVersion` is — the latter marks which release's conventions apply to
your data, and is never a package pin.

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

## Inputs: fetching, pinning, importing

An input is another repository this profile reads from. Two kinds can be
fetched, and one cannot:

| written as | what it is | fetchable |
|---|---|---|
| `path:../shared` | a directory, copied | yes |
| `git+file:///srv/shared`, `git+https://host/x.git` | a repository, checked out | yes |
| `github:owner/repo` | the same, expanded to `https://github.com/owner/repo.git` | yes |
| `https://archive.archlinux.org/repos` | a package mirror | **no** |

```lua
-- flake-or-init.lua
inputs = {
  shared = { url = "github:brahyangabi/cfg-shared", rev = "main" },
  arch   = { url = "https://archive.archlinux.org/repos", date = "2026-01-01" },
}
```

`arch-lua lock` does three things per input: it resolves the ref to a commit
(`git ls-remote`, or the `rev` itself when it is already a 40-hex id, which
needs no network), it fetches that commit into the cache, and it records both
what it resolved and a digest of the bytes that came back:

```
$ arch-lua lock
kept     arch       https://archive.archlinux.org/repos
                    not a source tree: pinned by its specification only
pinned   shared     github:brahyangabi/cfg-shared#main
                    3f2a1bc1 sha256:9c1f…e7
```

```json
{
  "version": 1,
  "inputs": {
    "shared": {
      "digest": "sha256:…",
      "spec": { "url": "github:brahyangabi/cfg-shared", "rev": "main" },
      "resolved": {
        "kind": "git",
        "rev": "3f2a1bc1…",
        "sha256": "sha256:9c1f…e7",
        "url": "https://github.com/brahyangabi/cfg-shared.git"
      }
    }
  }
}
```

`digest` covers the *specification* (so a drifted input is visible without
network); `resolved.sha256` covers the *bytes* (so the same commit can be
re-fetched and checked, and a directory that changed under the pin is refused):

```
$ arch-lua plan
arch-lua: hosts/t.lua: import 'input:work/modules/base.lua': input 'work':
  path:/srv/work now yields sha256:eaca…efa, but arch-lua.lock records sha256:e917…03a
  the source moved under the pin; run `arch-lua lock` (a directory has no ref
  to update; locking re-pins it)
```

`arch-lua lock` on its own never follows a *branch* that moved: it keeps the
commit it pinned. `--update` (all inputs) or `--update=NAME` (one) re-resolves.
A `path:` input is the exception, because there is no ref for it to follow:
locking re-pins the directory, which is the only thing that can mean. The
difference is deliberate — a commit is a fact you can go back to, a working
directory is a place that changes.

`examples/flakes/` is a two-directory version of this: a profile in `cfg/` and
its input in `shared/`, with the lock committed so you can see the pins.

### Importing from an input

```lua
-- hosts/desktop.lua
return {
  imports = { "input:shared/modules/base.lua" },
  ...
}
```

A module that lives in an input is named by where it came from —
`input:shared/modules/base.lua` — in `eval --defs`, in origins, and in error
messages. Its own relative imports resolve inside that tree, so an input can
have a `modules/` directory of its own.

An input named in an import but not declared, or one that is not fetchable, is
an error that says which:

```
arch-lua: hosts/t.lua: import 'input:sharedd/modules/base.lua': no input named 'sharedd'
  declared inputs: shared
```

### Overriding one input

```sh
arch-lua plan --override-input shared=path:../shared-work
arch-lua eval --override-input shared=git+file:///srv/shared
```

The override applies to that run only: the lock is neither consulted for that
input nor rewritten, and a note says so on stderr. It is the flag for iterating
on a shared module without committing, pinning, or touching anyone else's
inputs.

### Pins travel with the manifest

`plan --json` and every generation record carry an `inputs` block:

```json
"inputs": {
  "shared": { "kind": "git", "rev": "3f2a1bc1…", "sha256": "sha256:9c1f…e7" }
}
```

It is part of the manifest, so it is part of the manifest hash: a generation
says which commits the config was evaluated with, not only what came out of it.
A profile with no inputs has no `inputs` key at all, so its hash does not move.

```
$ arch-lua plan
  inputs      shared @ 3f2a1bc1
```

### Where fetched trees live

`$ARCH_LUA_INPUTS_DIR`, else `$XDG_CACHE_HOME/arch-lua/inputs`, else
`~/.cache/arch-lua/inputs` — one directory per input, keyed by commit (git) or
by tree digest (a copied directory). Trees are content-only: `.git` is not part
of one, so a clone and a copy of the same files digest identically.

Fetching is the only side effect any read command has, it never touches the
system, and `apply` on a machine without network still works from whatever the
cache already holds. A `resolved` entry with no tree in the cache is therefore
a state worth naming rather than a silent re-download:

```
$ arch-lua plan
warning: input 'shared' is declared but never fetched
  run: arch-lua lock
```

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
