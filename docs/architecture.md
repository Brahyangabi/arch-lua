# How evaluation works

`arch-lua plan` is a pure function of the repository. No system state is read,
nothing is written. That property is what makes the reconciler (milestone 2)
pleasant to build and the whole thing testable on a machine that is not Arch.

## Pipeline

```
flake-or-init.lua          hosts = { desktop = "hosts/desktop.lua" }, default = "desktop"
        |
        v
lib/modules.lua            follow `imports` depth-first, dedupe, detect cycles
        |                  `input:NAME/...` resolves through lib/inputs.lua, so a
        |                  module may live in another repository, fetched and pinned
        |                  -> modules in evaluation order (imports before importers)
        v
lib/options.lua            collect every `options` table into one tree
        |                  -> leaves (with type + default) and groups
        v
lib/eval.lua (flatten)     walk each module's `config` table, turning assignments
        |                  into definition records:
        |                    { path, value, priority, order, conditions, origin, seq }
        |                  `mkIf` adds a condition, `mkForce`/`mkDefault` set the
        |                  priority, `mkBefore`/`mkAfter` set the order, `mkMerge`
        |                  fans out, and `origin` tracks file:line
        v
lib/eval.lua (resolver)    resolve one option at a time, on demand:
        |                    1. drop definitions whose conditions are false
        |                    2. force thunks (functions) with the config proxy
        |                    3. lib/merge.lua: priority filter, then merge/agree
        |                    4. validate the result against the type
        |                  results are cached; a resolution stack detects cycles
        v
resolved config            a plain table
        |
        v
lib/plan.lua               render the desired-state manifest (repos, packages,
                           files with sha256, users, groups, units) + manifest hash
```

## Why a resolver instead of two passes

Two passes (evaluate config, then evaluate conditions) cannot work: a condition
can depend on a value that is itself conditional. NixOS solves this with lazy
evaluation; Lua has no thunks in its syntax, so this engine makes functions the
explicit thunk and resolves options *on demand*, memoised, with a stack:

```
arch-lua: infinite recursion while evaluating config:
  services.sway.enable
  -> services.sway.enable
  hint: an option is defined in terms of its own value
```

That is why reading `config.x` while a module loads is an error rather than a
silent `nil`: the value genuinely does not exist yet, and pretending otherwise
would produce conditions that are always `false` — the worst kind of bug in a
config system.

## Definition records

Every assignment becomes a record, even when it looks like a plain value:

```lua
{ path = {"services","sway","gaps"}, value = 10, prio = 100, order = 1000,
  conds = {}, origin = "hosts/desktop.lua:31", seq = 7 }
```

That is what makes the error messages possible:

```
arch-lua: conflicting definitions for option 'services.sway.terminal'
    hosts/desktop.lua:12 (priority 100): "foot"
    modules/sway.lua:5 (priority 100): "kitty"
  hint: settle it with lib.mkDefault (...) or lib.mkForce (...)
```

Origin is `file:line` when the definition passed through `lib.mkIf`/`mkForce`
(their call site is captured with `debug.getinfo`), and just `file` for a plain
literal, because Lua table constructors do not carry line numbers. `arch-lua
options` and `eval --defs` use the same metadata to answer "who set this?".

## Merge rules

1. Drop definitions whose `mkIf` conditions are false.
2. Keep only the lowest priority among survivors (`mkForce` 50 < normal 100 <
   `mkDefault` 1000). This is the NixOS rule, and it is why `mkForce` can
   *replace* a list rather than append to it.
3. Mergeable types fold in `order` order (`mkBefore` 500 < normal 1000 <
   `mkAfter` 1500), then by definition order.
4. Non-mergeable types must agree; disagreement is a conflict listing all origins.

## Empty tables

`{}` is ambiguous in Lua and there is no way to tell a list from an attrset. The
engine treats it as *both* when validating (so `groups.wheel = {}` and
`packages = {}` both work), and the JSON encoder emits `{}` unless the table
carries the `Json.array` marker, which `plan` uses for the fields the manifest
schema defines as arrays.

## From manifest to machine

Evaluation produces the manifest; `lib/reconcile.lua` turns it into actions and
`lib/apply.lua` runs them. The shape is deliberately boring:

```
manifest ─┐
          ├─▶ backend.detect(ctx) ─▶ state ─▶ backend.plan(manifest, state)
machine ──┘                                              │
                                                         ▼
                              actions sorted by priority ─▶ execute ─▶ generation
```

Each backend owns one domain (`repos`, `pacman`, `files`, `users`, `systemd`) and nothing
else; the only thing they share is `lib/tools.lua`, which is where the root
directory, the tool path, the dry-run flag and the warning list live. `plan` and
`apply` call the same `detect` and `plan`; `apply` is the one that also calls
`execute`. That is why a plan can be trusted as a dry run — it is not a
re-implementation of the apply path, it is the first two thirds of it.

The same record is read back the other way: `lib/rollback.lua` turns a
generation plus its `backups/` directory into a restore plan, and writes a
generation of its own so the undo is undoable. It shares the lock, the root
directory and the dry-run rule with `apply`, and touches nothing a generation
did not record.

Detection is separated from execution at the level of `Tools.query` (always
runs) versus `Tools.run` (refuses under `--dry-run`), so a dry run still reads
the machine and still prints the real diff. `docs/apply.md` covers priorities,
backups, locking and the generation record.

## Deliberate limitations of milestone 1

- `files`, `users`, `systemd` are plain `attrsOf attrs`: per-entry defaults and
  per-entry type checking arrive with `types.submodule` (milestone 3). Conditions
  and merging work, but a typo like `files."/etc/x".txet` is only caught by the
  plan validator, not by the option tree.
- Only templates: `text = "..."` or `text = function(cfg)`, no `source`/`symlink`.
- No `mkMerge` at a leaf mixing types, no `functionsTo`, no `apply`.
