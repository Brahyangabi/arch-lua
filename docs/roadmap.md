# Roadmap

Done so far:

- **Milestone 1 — evaluator**: options, types, merging, priorities, `mkIf`,
  assertions, cycle detection, desired-state manifest.
- **Milestone 1.5 — bootstrap**: `arch-lua init`, flake-style `path#host`
  selection, `arch-lua.lock` with per-input digests, `arch-lua flake`/`lock`.

Next is the reconciler, which is where the interesting failure modes live.
Decisions below were made up front so later steps do not relitigate them.

## Decisions already taken

| question | decision |
|---|---|
| Package reconciliation | **Additive by default.** `plan` reports undeclared explicit packages; removal only with `archLua.prune = true`. `pacman -Rns` never runs without it. |
| `/etc` files | **Lua-rendered templates**, `text = "..."` or `text = function(cfg)`, with `mode`, `owner`, `group`. A static-file (`source`) mode is a later addition, not the primary path. |
| Rollback | **Owned state only**: pre-overwrite backups plus the recorded package list and versions. No btrfs/zfs assumption and no bootloader entries. A snapshot backend may be added behind an interface; it must never be required. |
| Runtime | Lua 5.4, stdlib only. JSON and SHA-256 in-tree. No luarocks at runtime. |

## Milestone 2 — the reconciler (`apply`)

- `lib/backends/pacman.lua`: `plan(current, desired)` → actions; `apply(actions)`.
  Full `pacman -Syu` first (never a partial upgrade), `--needed` for installs,
  `--print-format` for dry runs.
- `lib/backends/files.lua`: write with a `.arch-lua-tmp` + atomic rename, mode and
  ownership, `backup` to `/var/lib/arch-lua/backups/<gen>/<path>` before the first
  overwrite, drift detection (hash differs from the last applied manifest → warn,
  back up, overwrite).
- `lib/backends/users.lua`: `useradd`/`usermod`/`groupadd` from the desired state,
  with the mutable-users rule: never touch a password hash unless one is declared.
- `lib/backends/systemd.lua`: enable/disable units, `daemon-reload`, restart only
  what changed.
- Locking: `flock` on `/run/arch-lua/lock`; refuse to run twice.
- Activation order: preflight → plan → confirm → packages → files → users →
  services → reload → write generation + manifest.
- `--dry-run`, `--json`, `--yes`, `--no-remove`.

## Milestone 3 — generations and rollback

- `/var/lib/arch-lua/generations/NNNN.json`: the applied manifest, the action log,
  and package versions from `pacman -Q`.
- `arch-lua rollback [N]`: restore files from that generation's backups, reinstall
  the recorded versions from `/var/cache/pacman/pkg` when still present, otherwise
  say exactly which packages cannot go back (never silently half-roll-back).
- `arch-lua generations`, `arch-lua gc`.
- `diff`: desired manifest vs the last applied one, per file and per package.

## Milestone 4 — the rest of the surface

- `types.submodule` so `files`, `users` and `systemd` get per-entry defaults and
  type checking (and typos in keys are caught during evaluation, not in the plan).
- Extend `arch-lua.lock` (which already pins input *specs*) with content digests
  and a `resolved` field once inputs are actually fetched: an Arch Linux Archive
  date for repo packages, and package versions per generation. AUR stays
  explicitly best-effort.
- Secrets: `age`/`sops` behind a backend interface, decrypted at apply time to the
  target path, never logged, never in the manifest.
- `PKGBUILD` installing to `/usr/lib/arch-lua` + `/usr/bin/arch-lua`, and
  `/etc/arch-lua/active.lua` as the bootstrap pointer to an approved profile.
- A systemd unit to check for drift (`arch-lua diff --exit-code`).
