# example: a profile, and the input it is built from

`cfg/` is a profile. `shared/` is its *input*: a small module library that the
profile reaches as `input:shared/modules/...`. They are two directories here so
the example stays self-contained and offline; in real use `shared` is another
repository, and **nothing in `cfg/` changes except the `inputs` table**.

```
cfg/flake-or-init.lua      hosts + inputs (shared = path:../shared)
cfg/arch-lua.lock          spec digests, and the pins that came back
cfg/modules/base.lua       the option surface (incl. the services tree)
cfg/hosts/workstation.lua  imports modules/* + input:shared/*
shared/modules/audio.lua   audio.* options, packages, a rendered pipewire drop-in
shared/modules/dev.lua     dev.* options, packages, a rendered file
```

Two things worth noticing in `shared/`: a module in an input declares its own
options (`audio.bluetooth`, `dev.languages`), so a host configures it like any
other option; and it can set `config.services.*`, because the *profile* declares
that tree in `modules/base.lua`. An input is not a special kind of module.

## Look at it

```sh
cd examples/flakes/cfg
arch-lua flake                          # the inputs, and what they are pinned to
arch-lua plan --root-dir /tmp/rehearse  # the packages and files they contribute
```

With `arch-lua` not on `PATH`, use `../../../bin/arch-lua` from here.

`flake` reads the lock and never fetches:

```
flake     …/examples/flakes/cfg/flake-or-init.lua
default   workstation
hosts     workstation -> hosts/workstation.lua
inputs    arch = https://archive.archlinux.org/repos
            pinned by its specification only (not a source tree)
          shared = path:../shared
            sha256:b9e3c57a…, cached
lock      arch-lua.lock is up to date (2 inputs)
```

`plan` shows where the input ended up — no `input:` line in the packages,
because by then an input is not a thing: it is a package list and a file.

```
  packages    bluez, bluez-utils, fd, git, htop, jq, neovim, pipewire, …
  services    bluetooth, pipewire
  inputs      shared @ sha256:b9e3c57a4ef9
  files       3 managed
    /etc/dev-languages.conf                          93 B  0644 root:root
    /etc/greeting                                    23 B  0644 root:root
    /etc/pipewire/pipewire.conf.d/10-quantum.conf   115 B  0644 root:root
```

## Change the input, then re-pin

The lock pins the *bytes*, so editing `shared/` makes `plan` refuse rather than
quietly apply something the lock does not describe:

```sh
$EDITOR ../shared/modules/audio.lua
arch-lua plan --root-dir /tmp/rehearse
# arch-lua: input 'shared': path:../shared now yields sha256:eaca…, but
#   arch-lua.lock records sha256:b9e3…
#     the source moved under the pin; run `arch-lua lock` (a directory has
#     no ref to update; locking re-pins it)

arch-lua lock                  # re-pins the directory: that is the new truth
arch-lua plan --root-dir /tmp/rehearse
```

A *copied directory* re-pins with plain `lock`, because there is no upstream ref
for it to follow — the directory is the source. A **git input** keeps its commit
until you say `--update` (or `--update=NAME`) or ask for a specific `rev`.

## Try a change without re-pinning anything

```sh
cp -r ../shared /tmp/shared-work
$EDITOR /tmp/shared-work/modules/audio.lua
arch-lua plan --root-dir /tmp/rehearse --override-input shared=path:/tmp/shared-work
```

stderr says `note: input 'shared' overridden to path:/tmp/shared-work for this
run`, the lock is not consulted for that input and not rewritten, and every
other input keeps its pin.

## Make it a real input

Only `cfg/flake-or-init.lua` changes:

```lua
inputs = {
  shared = { url = "github:brahyangabi/cfg-shared", rev = "main" },
  -- or: { url = "git+https://git.example.com/cfg-shared.git", rev = "v1.2.0" }
  -- or: { url = "git+file:///srv/git/cfg-shared", rev = "3f2a1bc1…" }
},
```

`arch-lua lock` then resolves `main` to a commit and records both:

```json
"shared": {
  "digest": "sha256:…",
  "spec": { "url": "github:brahyangabi/cfg-shared", "rev": "main" },
  "resolved": {
    "kind": "git",
    "rev": "3f2a1bc1…",
    "sha256": "sha256:9c1f…",
    "url": "https://github.com/brahyangabi/cfg-shared.git"
  }
}
```

From then on `plan` checks out that commit, verifies the tree digest, and says
so if it ever stops matching. `--update` follows `main` when you want it to.

Fetched trees live outside the repository, in `$XDG_CACHE_HOME/arch-lua/inputs`
(override with `ARCH_LUA_INPUTS_DIR`), so nothing here is generated into `cfg/`
except `arch-lua.lock`.
