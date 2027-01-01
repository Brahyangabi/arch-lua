# Roadmap

Done so far:

- **Milestone 1 — evaluator**: options, types, merging, priorities, `mkIf`,
  assertions, cycle detection, desired-state manifest.
- **Milestone 1.5 — bootstrap**: `arch-lua init`, flake-style `path#host`
  selection, `arch-lua.lock` with per-input digests, `arch-lua flake`/`lock`.
- **Milestone 2 — reconciler**: `arch-lua apply` converges packages, `/etc`
  files, accounts and units; generations, backups, locking, `--root-dir`
  rehearsal and a test suite that runs it all against fake tools.

Next is the rest of milestone 3 — rollback and `gc` shipped, `diff` and atomic
writes did not. Decisions below were made up front so later steps do not
relitigate them.

## Decisions already taken

| question | decision |
|---|---|
| Package reconciliation | **Additive by default.** `plan` reports undeclared explicit packages; removal only with `archLua.prune = true`. `pacman -Rns` never runs without it. |
| `/etc` files | **Lua-rendered templates**, `text = "..."` or `text = function(cfg)`, with `mode`, `owner`, `group`. A static-file (`source`) mode is a later addition, not the primary path. |
| Rollback | **Owned state only**: pre-overwrite backups plus the recorded package list and versions. No btrfs/zfs assumption and no bootloader entries. A snapshot backend may be added behind an interface; it must never be required. |
| Runtime | Lua 5.4, stdlib only. JSON and SHA-256 in-tree. No luarocks at runtime. |

## Milestone 2 — the reconciler (`apply`) — done

What shipped, as built (see `docs/apply.md` for the reasoning):

- `lib/tools.lua` — the single fork point for the filesystem, subprocesses and
  warnings. `--root-dir` moves the filesystem, `ARCH_LUA_TOOLPATH` moves the
  binaries; nothing else in the backend code knows about either.
- `lib/backends/pacman.lua` — `-Syu` first and only when needed, `-S --needed
  --noconfirm`, AUR through `archLua.aurHelper` (reported as `available`, not
  silently assumed), `-Rns` only under `prune` and never for `keepPackages`.
- `lib/backends/files.lua` — SHA-256 per file, pre-overwrite backup to
  `/var/lib/arch-lua/backups/<gen>/<path>`, mode/owner as separate actions,
  removal only for files whose content is still the one we wrote.
- `lib/backends/users.lua` — `groupadd`/`useradd`/`usermod` for groups, shell and
  supplementary groups; passwords are a `blocked` action until secrets exist.
- `lib/backends/systemd.lua` — `is-enabled` detection, `daemon-reload`, then
  enable/disable, with `--root=DIR` when not the live root.
- `lib/reconcile.lua` — detect → plan → sort by priority → execute, one action
  log for every backend.
- `lib/apply.lua` — `mkdir` lock with pid + stale detection (`kill -0` and
  `ps -p`), baseline from the last *complete* generation, generation written
  whether or not every action succeeded.
- CLI: `plan`, `apply`, `generations`, plus `--dry-run`, `--yes`, `--no-remove`,
  `--no-upgrade`, `--root-dir`, `--verbose`, `--diff`.
- Tests: `tests/test_apply.lua` (21 checks) against stateful fake tools in
  `tests/fixtures/fakebin/`, so idempotence is verified rather than assumed.

Deviations from the plan above, and why: `--print-format` was dropped in favour
of diffing `pacman -Qqen`/`-Qqem` (one query, no version-format parsing);
`flock` was replaced by an atomic `mkdir` + pid file, which is portable across
the `io.popen` boundary and survives the process being killed; atomic
`.arch-lua-tmp` + rename is still to do (a failed write leaves the old file
intact today only because writes happen after the backup).

## Milestone 2.5 — the services layer (done)

`services.<name>.enable` as one declaration that expands into a package, a
unit, a group, an account and a config file — the mechanism NixOS's 20k modules
are built on, with 51 definitions in `lib/services/`. Expanded in
`lib/plan.lua` before the manifest exists, so nothing downstream knows services
are a thing. `docs/services.md` has the contract and the limits (no restart on
change, no firewall, no secrets).

## Milestone 3 — rollback

- ✅ `/var/lib/arch-lua/generations/NNNN.json`: the applied manifest, the action
  log, and package versions from `pacman -Q`.
- ✅ `arch-lua generations`.
- ✅ `arch-lua rollback [N]`: restore files from that generation's backups,
  reinstall the recorded versions from `/var/cache/pacman/pkg` when still present
  (`--packages`), otherwise say exactly which packages cannot go back (never
  silently half-roll-back). `docs/rollback.md` has the whole contract.
- ✅ `arch-lua gc`: forget generations past a retention count, with their
  backups; the newest complete generation always survives, because it is the
  baseline `apply` diffs against.
- `diff`: desired manifest vs the last applied one, per file and per package.
- `arch-lua apply --atomically`: write to `.arch-lua-tmp` and rename per file.

## Milestone 4 — the rest of the surface

- `types.submodule` so `files`, `users` and `systemd` get per-entry defaults and
  type checking (and typos in keys are caught during evaluation, not in the plan).
- ✅ `arch-lua.lock` grew a `resolved` field: `lib/inputs.lua` fetches
  `path:`/`git+`/`github:` inputs into a cache, pins the commit and the tree
  digest, and refuses bytes that do not match the pin.
  ✅ `imports = { "input:NAME/modules/x.lua" }` and
  `--override-input NAME=URL`.
  ✅ `archLua.archiveDate`: the package-level pin, in the profile, converged as a
  dated `/etc/pacman.d/mirrorlist` and `pacman -Syyuu`.
  An Arch Linux Archive date still has no content digest (a mirror is not a
  source tree, and the lock says so instead of pretending), and package versions
  per generation are recorded by rollback.
- Secrets: `age`/`sops` behind a backend interface, decrypted at apply time to the
  target path, never logged, never in the manifest.
- `PKGBUILD` installing to `/usr/lib/arch-lua` + `/usr/bin/arch-lua`, and
  `/etc/arch-lua/active.lua` as the bootstrap pointer to an approved profile.
- A systemd unit to check for drift (`arch-lua diff --exit-code`).
