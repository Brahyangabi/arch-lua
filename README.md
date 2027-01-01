# arch-lua

Declarative Arch Linux, in Lua — the *evaluation model* of NixOS without pretending
to have its guarantees.

Milestones so far: the **evaluator** (modules, options, types, merging,
priorities, `mkIf`, assertions, cycle detection, desired-state manifest),
**bootstrap** (`arch-lua init`, flake-style `path#host` selection,
`arch-lua.lock`) and the **reconciler** — `arch-lua apply` really installs
packages, writes `/etc`, creates accounts, enables units, and records every run
as a generation you can inspect. `plan` is the dry run of the same code path.

```
$ ./bin/arch-lua plan
arch-lua plan -- host desktop

  packages    base, fd, git, grim, htop, jq, linux, linux-firmware,
              man-db, neovim, networkmanager, noto-fonts, openssh,
              pipewire, pipewire-pulse, ripgrep, slurp, sudo, sway,
              swaybg, swayidle, swaylock, systemd, ttf-jetbrains-mono,
              vim, wireplumber, wl-clipboard, wofi, xorg-xwayland
  prune       no (additive)

  files       3 managed
    /etc/sway/config            1.4 KiB  0644 root:root  45d6f1903ffc01fa
    /etc/sway/host-extra.conf      79 B  0644 root:root  17d95eb0009c2e20
    /etc/vconsole.conf             37 B  0644 root:root  84e2e668efb3f9fd

  users       1 user(s), 3 group(s)
              brahyan
              audio, video, wheel

  units       1 system, 1 user
              fstrim.timer
              swaybg

  changes     9 pending
    + upgrade system (pacman -Syu)
    + install 28 package(s): base, fd, git, grim, ... (24 more)
    + add group wheel
    + add user brahyan
    + create /etc/sway/config (1.4 KiB)
    + create /etc/sway/host-extra.conf (79 B)
    + create /etc/vconsole.conf (37 B)
    + systemd daemon-reload
    + enable unit fstrim.timer

  manifest    sha256:e471ef7545c9227f534ded7dae73792dd764d96e4db7a04e5e77575522d8f6ac

  (dry run: nothing was installed, written or reloaded)
```

The `changes` block is the whole point: it is computed by diffing the manifest
against the machine, and `apply` executes exactly that list.

## Start a profile from nothing

On a fresh Arch install, one command:

```sh
sudo pacman -S lua
git clone https://github.com/Brahyangabi/arch-lua.git
cd arch-lua

./bin/arch-lua init                       # profile for this hostname
./bin/arch-lua init --from-system         # ...seeded from the running machine
./bin/arch-lua init ~/cfg --host laptop   # into another directory
./bin/arch-lua plan                       # dry run; nothing is touched
```

That writes an entry file, a host, `modules/base.lua`, a sway module with a
rendered `/etc/sway/config`, `secrets/` (encrypted material only), and a fresh
`arch-lua.lock`. `--from-system` seeds packages from `pacman -Qqen` /
`pacman -Qqem` and adds the invoking user; without pacman it degrades to a note.

## Requirements

- Lua 5.4 **or** 5.5 (`pacman -S lua` on Arch now gives 5.5; `lua5.4` on Debian).
  Both are tested: 5.5 makes `for` control variables read-only, so the code never
  assigns to a loop variable (there is a source-scanning test for it)
- nothing else. No luarocks, no vendored libraries: JSON and SHA-256 are in-tree,
  because a config tool that needs a package manager to install itself is not a
  config tool you want in your boot path.

## Commands

| command | what it does |
|---|---|
| `init [DIR]` | generate a working profile (dry run elsewhere; writes only in DIR) |
| `plan` | render the desired-state manifest and the changes it implies (never touches anything) |
| `apply` | converge the machine: repositories, packages, files, users, units; records a generation |
| `generations [--json]` | list what each apply did |
| `rollback [N]` | undo the newest generation (or everything newer than `N`): restore the files it replaced, with `--packages` the versions the cache still has |
| `gc [--keep N]` | forget old generations and their backups; the newest complete one always survives |

`services.<name>.enable` is the shorthand for the things that always travel
together: a package, a unit, a group and a config file. 51 definitions ship,
from `bluetooth` and `openssh` to `libvirtd`, `postgresql`, `pipewire` and `samba`; a
definition is one file and is expanded before the manifest is built, so
`apply`, `rollback` and `gc` see ordinary actions. See `docs/services.md`.
| `machine [--json]` | what `/etc/arch-lua/active.lua` says this machine is running |
| `import-packages` | write `modules/packages.lua` from `pacman -Qqen`/`-Qqem` on this machine |
| `eval` | print the fully resolved config as JSON |
| `eval --defs` | also show which module defined which option, and at what priority |
| `check` | evaluate, run assertions, validate the manifest (catches a package declared twice) |
| `options` | list every declared option with its type, default and origin |
| `flake` | default host, hosts, inputs and lock state |
| `lock` | resolve and fetch `inputs`, pin commits + tree digests |
| `hosts` | list hosts from `flake-or-init.lua` |
| `version` | print the version |

Flags: `--host NAME`, `--repo DIR`, `--entry FILE`, `--json`, `--out FILE`,
`--diff`, `--dry-run`, `--yes`, `--no-remove`, `--no-upgrade`, `--root-dir DIR`,
`--verbose`.

## Applying

```
arch-lua plan                      # what would change (exit 0, no side effects)
sudo arch-lua apply                # print the changes, ask, then converge
sudo arch-lua apply --yes          # no prompt (scripts, first boot)
sudo arch-lua apply --dry-run      # evaluate + plan as root, change nothing
arch-lua apply --root-dir /mnt/x   # rehearse into a directory, no root needed
```

`apply` is built to be trustworthy when it is wrong:

- **The plan is printed first**, and `--yes` is the only way to skip the prompt.
  A dry run never takes the lock and never writes.
- **One lock**, `$runDir/lock`, taken with `mkdir`. A second apply refuses to
  start while a live pid holds it; a lock whose pid is gone is broken with a
  note. `kill -0` alone is not trusted — it fails with EPERM for root's
  processes, which is exactly the case that matters.
- **Back up before overwrite.** Every `/etc` file is copied to
  `/var/lib/arch-lua/backups/<generation><path>` before it is replaced or
  removed, so the previous content is always on disk.
- **A repository you declare is converged, not assumed.** `archLua.repos` adds
  the stanza as a marked block in `/etc/pacman.conf`, imports and signs the
  keys, and only writes the stanza once the key is trusted — an untrusted repo
  in that file breaks every later `pacman -Syu`, not just ours.
- **A date is a version.** `archLua.archiveDate = "2026-11-01"` points the
  managed `/etc/pacman.d/mirrorlist` at `archive.archlinux.org` for that day and
  syncs with `pacman -Syyuu`, so a machine can be rebuilt on the packages it was
  known good with — including going back. Arch has no partial upgrades, so it
  moves the whole machine; `plan` says so before anything runs.
- **Additive by default.** Packages are installed, never removed, unless
  `archLua.prune = true` or `--prune`; `--no-remove` wins over both for one run,
  and `archLua.keepPackages` is never touched.
- **Hand edits are respected, once.** If a file that is no longer declared was
  edited by you, it is left alone and reported, not deleted.
- **Failures do not stop the world.** Each action is independent and recorded
  with its result; the generation is marked `complete: false` when anything
  failed, and incomplete generations are never used as the baseline for the
  next diff.
- **A generation is written either way** to
  `/var/lib/arch-lua/generations/NNNN.json`: the actions and their messages,
  which files were backed up, the package versions as `pacman -Q` reports them,
  and the full manifest. `arch-lua generations` lists them, and `arch-lua
  rollback` uses them to put back what a generation replaced — see
  `docs/rollback.md`.

`apply --root-dir DIR` points the same code at a directory instead of `/`, which
is how the test suite exercises it without root, and how you can rehearse a
laptop profile from a rescue system. The target is treated as a machine, never
as a pretend filesystem: pacman gets `--root DIR --dbpath DIR/var/lib/pacman`
and is skipped if that directory has no database of its own, `useradd`/`groupadd`
get `--root DIR`, `systemctl` gets `--root=DIR` — so a rehearsal into `/tmp`
cannot install packages or create accounts on the machine running it. See
`docs/apply.md`.

### Flake-style selection

```
arch-lua plan              # default host, repo found above the cwd
arch-lua plan .#desktop    # host "desktop" from the repo in .
arch-lua plan /srv/cfg#web # absolute path
```

`flake-or-init.lua` plays the role of `flake.nix` (`default`, `hosts`, `inputs`),
`arch-lua.lock` the role of `flake.lock`, and `arch-lua flake` / `arch-lua lock`
the role of `nix flake show` / `nix flake lock`.

`inputs` really are fetched, pinned and importable: `path:`, `git+https://`,
`git+file://` and `github:owner/repo` inputs are cloned into a cache, the lock
records the commit *and* a digest of the bytes, and a module can
`imports = { "input:shared/modules/base.lua" }` out of one. `arch-lua lock`
never follows a branch that moved — `--update` does that — and
`--override-input shared=path:../work` swaps one input for a single run. An Arch
mirror is not a source tree, and the lock says `pinned by its specification
only` rather than pretending otherwise.

`examples/flakes/` is the smallest complete one: a profile in `cfg/` that
imports two modules out of an input in `shared/`, with the lock committed so the
pinned bytes are visible. Its README walks through `flake`, `plan`, re-locking
after an edit, `--override-input`, and the one-line change that turns the
directory into `github:you/that-repo`.

## A real profile to start from

`examples/cachyos-niri/` is a complete profile for one workstation — CachyOS,
niri, zsh, pipewire, steam, the dev toolchains — split into eleven modules and
ten generated KDL config files. Copy it, run `arch-lua import-packages` to pull
in the packages your machine actually has, then edit.

```
examples/cachyos-niri/
  hosts/cachyos.lua          imports + overrides only
  modules/base.lua           options + what every Arch box needs
  modules/niri.lua           compositor, helper daemons, the ten KDL files
  modules/files/niri/*.lua   one template per KDL file
  modules/{shell,audio,gaming,dev,media,web,users,packages}.lua
```

It is also a test: `tests/test_examples.lua` evaluates it, renders every file
and checks that disabling a feature removes its packages.

## The DSL

A host is a module. Modules are plain Lua tables returning `imports`, `options`,
`config`, `assertions` and `warnings`.

```lua
-- hosts/desktop.lua
return {
  imports = { "modules/base.lua", "modules/sway.lua" },

  config = {
    archLua = {
      hostName = "desktop";
      packages = { "neovim", "ripgrep", "jq" };   -- merges with base.lua's list
      prune = false;
    };

    services = {
      sway = { enable = true; terminal = "foot"; gaps = 10 };
    };

    users = {
      users = {
        brahyan = { groups = { "wheel", "video" }; shell = "/bin/bash" };
      };
    };

    files = {
      ["/etc/vconsole.conf"] = { text = "KEYMAP=br-abnt2\n"; mode = "0644" };
      ["/etc/sway/host-extra.conf"] =
        lib.mkIf(function(cfg) return cfg.services.sway.enable end, { text = "..."; });
    };
  },
}
```

```lua
-- modules/sway.lua
return {
  options = {
    services = {
      sway = {
        enable   = { type = types.bool, default = false, description = "Enable sway." };
        terminal = { type = types.str,  default = "foot" };
        gaps     = { type = types.port, default = 4 };
      },
    },
  },

  config = {
    archLua = {
      packages = lib.mkIf(function(cfg) return cfg.services.sway.enable end, { "sway", "swayidle" });
    },
    files = {
      ["/etc/sway/config"] = lib.mkIf(
        function(cfg) return cfg.services.sway.enable end,
        { text = function(cfg) return renderSway(cfg) end }
      ),
    },
  },
}
```

### The one thing Lua forces you to do differently

Nix is lazy; Lua is not. Anything that depends on *other* options must be a
function, because option values do not exist yet while modules are loading:

```lua
text       = function(cfg) return render(cfg) end          -- file content
lib.mkIf(function(cfg) return cfg.x.enable end, { ... })   -- condition
assertion  = function(cfg) return #cfg.archLua.packages > 0 end
```

The engine calls those functions with the fully resolved config, so cycles are
still detected and reported instead of hanging. Reading `config.foo` directly
while a module loads produces an error that shows the fix. `lib.mkIf` also
accepts a plain boolean or an option-path string (`lib.mkIf("services.sway.enable", ...)`).

### Semantics you get

- **Types** — `bool`, `int`, `port`, `str`, `path`, `package`, `lines`, `attrs`,
  `listOf`, `attrsOf`, `enum`, `nullOr`, `oneOf`. Invalid definitions are
  reported with the module and line that defined them.
- **Merging** — lists concatenate, `lines` join, attrsets merge per key.
- **Priority first, then merge** — as in NixOS: `mkForce` (50) beats normal (100)
  beats `mkDefault` (1000); only the winning priority merges. So `mkForce` really
  replaces a list instead of appending to it.
- **Ordering** — `mkBefore` (500) / `mkAfter` (1500) / `mkOrder n` order list
  elements within the winning priority.
- **Conflicts** — two definitions at the same priority with different values is
  an error listing every origin and the way out.
- **`mkIf`** — works on option paths *and* inside values: `files = { ["/etc/x"] =
  lib.mkIf(cond, {...}) }` drops the key when false; a dropped element inside a
  list is removed too.
- **Assertions** — collected (not fail-fast), so you see all of them at once;
  they block `plan` the same way they would block an apply.
- **Imports** — resolved relative to the importing file, then the repo root;
  deduplicated; cycles reported.

## Layout

```
flake-or-init.lua     entry point: hosts, default, inputs (the flake.nix role)
arch-lua.lock         pinned input specs and fetched trees (flake.lock)
hosts/desktop.lua     machine-specific overrides
modules/base.lua      option surface + baseline (packages, files, users, systemd)
modules/sway.lua      compositor module
modules/files/        templates, loaded with lib.load()
lib/                  the engine (options, types, merge, eval, plan, json, sha256,
                      scaffold, flakeref, lock, inputs, services, tools,
                      reconcile, apply, generations)
lib/backends/         repos, pacman, files, users, systemd — one file per domain
bin/arch-lua          launcher
tests/                plain-Lua tests: 304 checks, no framework
tests/fixtures/       fake pacman/systemctl/useradd for apply tests
```

`/var/lib/arch-lua/` (generations, backups) and `/run/arch-lua/` (lock) are the
reconciler's territory. `/etc/arch-lua/` holds the record `apply` writes after
each run — `active.lua` (host, generation, hash, repo) and `manifest.json` (the
full applied manifest) — so a machine can describe itself without the git
checkout. The repository remains the source of truth; nothing is read back from
`/etc` to build a plan.

## Tests

```
make test          # or: lua tests/run.lua
make test LUA=lua5.4    # both supported versions
```

175 checks, no framework, no luarocks. The reconciler tests drive the real CLI
against a fake root and fake tools, so `apply` is exercised end to end without
root and without pacman.

## What this cannot do

Being explicit, because "NixOS on Arch" is mostly a promise about guarantees:

| NixOS | here |
|---|---|
| Declarative modules, options, types, priorities | **yes**, faithfully |
| Generations | **yes**: a JSON record per apply — actions, backups, versions, manifest. Not atomic; no bootloader entries, no kernel switch |
| Rollback | **planned**: the data is recorded (backups + versions), the command that replays it is milestone 3 |
| Reproducibility | **no**: Arch is rolling and pacman is not content-addressed. Best effort is a version lock plus the Arch Linux Archive |
| Purity / hermetic builds | **no**: AUR `makepkg` runs unsandboxed |
| Atomic filesystem snapshots | **no**: no btrfs/zfs assumption. Rollback restores files and reinstalls recorded versions from the pacman cache when available |

Read `docs/modules.md` for writing your own module (including a "coming from
Luau" table), `docs/architecture.md` for how evaluation and reconciliation work,
`docs/apply.md` for the transaction and its backends, `docs/flake.md` for the
flake mapping and its honest limits, and `docs/roadmap.md` for what is next.
