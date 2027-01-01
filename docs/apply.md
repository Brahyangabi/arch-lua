# How `apply` works

`plan` and `apply` are the same computation; `apply` is the one that runs the
result. This document is about everything between "the manifest exists" and
"the machine changed".

## The pipeline

```
config ──▶ Plan.build ──▶ manifest ──┐
                                     ├─▶ Reconcile.plan ──▶ actions ──▶ print
machine state ──▶ backends.detect ───┘                             │
                                                                   ▼
                                                    Apply.transaction ──▶ generation
```

`detect` reads the machine, `plan` diffs the manifest against what it read, and
`execute` runs each action. Nothing in `detect` mutates anything, which is what
makes `plan` safe to run as often as you like and `--dry-run` honest: it calls
the same three functions and stops before the third.

## The single fork point

Every backend talks to the outside world through `lib/tools.lua`, which builds a
context:

```lua
{ rootDir = "/", toolPath = nil, dryRun = false, log = {}, commands = {}, queries = {}, warnings = {} }
```

- `Tools.path(ctx, "/etc/sway/config")` → `/etc/sway/config`, or
  `/mnt/target/etc/sway/config` under `--root-dir`.
- `Tools.command(ctx, "pacman", {...})` → an argv table prefixed with
  `$ARCH_LUA_TOOLPATH` when set, so tests can swap in fake binaries.
- `Tools.query(...)` always runs; `Tools.run(...)` refuses under `dryRun` and
  records the command instead. Detection must use `query` — a dry run still has
  to know what is installed to tell you what would change.
- `Tools.warn(ctx, ...)` collects notes that the CLI prints on **stderr** and
  that `--json` includes as `notes`, so stdout stays machine-readable.

That is the whole testability story: `--root-dir` moves the filesystem,
`ARCH_LUA_TOOLPATH` moves the binaries, and the suite therefore runs the real
reconciler on a fake machine with no root and no pacman.

## Order

Actions are sorted by `priority`, then by the order they were generated. The
numbers are deliberate:

| priority | backend | action | why here |
|---|---|---|---|
| 5 | repos | `conf` / `keys` / `unconf` | a repo has to exist before anything from it is installed |
| 6 | repos | `keys` (`pacman-key --recv-key`, `--lsign-key`) | the key is what makes the stanza safe |
| 7 | repos | `conf` (marked block in `/etc/pacman.conf`) | after the key, before the sync that reads the new database |
| 10 | pacman | `sync` (`pacman -Syu`) | a partial-upgrade install is the classic Arch breakage; upgrade first or not at all |
| 15 | pacman | `asexplicit` (`-D --asexplicit`) | promote what is already on disk as a dependency |
| 20 | pacman | `install` (`-S --needed --noconfirm`) | before files that may need the packages |
| 25 | pacman | `aur` (helper `-S --needed`) | after sync, since `makepkg` builds against the new system |
| 30 | users | `groupadd` | groups before users, so `-G` can name them |
| 35 | users | `useradd` (`-m -s SHELL -c COMMENT -G ...`) | |
| 36 | users | `usermod -aG` | only the missing supplementary groups |
| 37 | users | `usermod -s` | shell drift |
| 38 | users | `password` | **blocked**: secrets are not decrypted yet |
| 50 | files | `write` | after accounts, so ownership can be applied |
| 51 | files | `mode`, `owner` | separate action so a mode-only fix touches no content |
| 59 | systemd | `daemon-reload` | after units may have changed on disk |
| 60 | systemd | `enable` / `disable` (`--root=DIR` off-root) | last |
| 90 | pacman | `remove` | only with prune; after installs so a rename is not a window of nothing |
| 95 | files | `remove` | last: content that nothing references any more |

## Backends

**pacman** (`lib/backends/pacman.lua`). Sync runs once, first, and only when
there is something to install, remove or `--no-upgrade` is absent — or when the
snapshot date moved (see below), because that changes where every package comes
from even if nothing else in the profile did.

Three sets are read, not two: `-Qqen` (explicit), `-Qqem` (foreign/AUR) and
`-Qq` (everything installed). The third one matters because a package that is
installed *as a dependency* is satisfied — declaring it must not plan a
reinstall. It plans `pacman -D --asexplicit` instead, which promotes the package
so pacman knows a human wants it and `prune` can never take it away. Without
that, a profile declaring `alsa-plugins` (usually a dependency) claims to need
"install 117 packages" on a machine where they are all present.

AUR packages are compared against `pacman -Qqem`;
declared-but-missing AUR packages go through `archLua.aurHelper` (default
`paru`) and are reported as `available` rather than silently assumed. If pacman
is missing the backend warns, plans the file/user/unit work anyway, and says so
on stderr. Removal requires `archLua.prune = true`, minus `keepPackages`, minus
`--no-remove`.

Before planning installs, `pacman -Ssq` is asked for every package name the
configured repos have. A declared name that is missing from that list is
reported: pacman aborts the *whole* transaction for one unknown target, so a
single typo means 47 good packages do not install either. (`delta` is
`git-delta`; `watch` is a binary from `procps-ng`; `dxvk` is only a name other
packages *provide*, which is why declaring it produces a provider prompt instead
of a package.)

When the profile declares both a repo and AUR packages, `pacman -Sl <repo>` is
asked which of them the repo already ships — a profile that declares
chaotic-aur and then builds `zen-browser-bin` from the AUR is doing the slow
thing by accident, and the note says which declaration to move.

## Snapshots: `archLua.archiveDate`

A rolling release has no version number, so "this machine is on 2026-11-01" can
only be a date. In the profile:

```lua
archLua = {
  archiveDate = "2026-11-01",   -- "" (the default) means the live mirrors
}
```

`Plan.build` turns that into one managed file, `/etc/pacman.d/mirrorlist`:

```
Server = https://archive.archlinux.org/repos/2026/11/01/$repo/os/$arch
```

The `[core]`/`[extra]`/`[multilib]` stanzas already `Include` that file, so the
date takes effect without `pacman.conf` being rewritten, and `files` and
`archiveDate` cannot both own it (that is a build error, not a precedence
rule). `plan` prints it as:

```
  snapshot    2026-11-01  (whole machine: pacman -Syyuu, downgrades allowed)
```

Three consequences are deliberate:

- **`-Syyuu`, not `-Syu`.** `-yy` re-reads every database because the URL
  underneath pacman changed; `-uu` is what makes going *back* possible at all,
  since `-Syu` only ever moves forward. Both flags are chosen from the action,
  so a generation records exactly which command ran.
- **All or nothing.** Arch has no partial upgrades: a snapshot is the whole
  machine at that date, so moving the date moves every package — including
  downgrades — in one transaction. Moving it *backwards* is announced before
  anything runs, and someone has to say `--yes`.
- **It pins Arch, not everything.** A third-party repo (chaotic-aur and friends)
  keeps its own servers, so its packages move with those mirrors. The profile
  gets a warning naming them, because "pinned" would otherwise be a promise the
  file cannot keep.

The one thing a snapshot cannot fix on its own is age: the packages carry the
signatures of that date, and a key revoked since is still revoked. When a sync
fails on a signature, `apply` says so in those terms and points at building the
keyring from the snapshot first; `SigLevel = Optional` is named as the
deliberate, snapshot-only way out rather than silently turning verification off.

The bigger pin — recording each package's exact version and hash in the
generation and refusing to roll back to something unverifiable — is the next
layer, and belongs to `arch-lua rollback`, not to the mirrorlist.

**repos** (`lib/backends/repos.lua`). A declared repository is three things: a
stanza in `/etc/pacman.conf`, the keys that sign it, and a database pacman can
read. The backend writes the stanza as a *marked block*

```
# arch-lua: begin chaotic-aur (managed by arch-lua; edits here are overwritten)
[chaotic-aur]
SigLevel = Required DatabaseOptional
Server = https://cdn-mirror.chaotic.cx/$repo/$arch
# arch-lua: end chaotic-aur
```

and never rewrites the rest of the file: `IgnorePkg`, `ParallelDownloads` and
your own repos are choices this profile knows nothing about. A repo whose
section is already in the file — written by you, by an installer, by a distro —
is detected and left alone, byte for byte. `prune` removes only the block
arch-lua itself wrote.

The key gate is the point of the backend. If `pacman-key --list-keys <fp>`
fails, the plan includes `keys` (`--recv-key` then `--lsign-key`) and the
`conf` action is **blocked** until that succeeds: a repo in `pacman.conf` whose
key is not trusted turns every later `pacman -Syu` into a signature error,
including the ones arch-lua did not run. A failure to reach the keyserver is
therefore a reported failure, not a half-configured system. Under `--root-dir`
the keyring of the target is inspected (`--gpgdir <root>/etc/pacman.d/gnupg`);
a target without one gets a note and no stanza — not knowing whether a key is
trusted is not the same as knowing it is, and a rehearsal that fails every time
teaches nobody anything.

One consequence worth knowing: importing a key and writing its stanza happen in
different runs. The first `apply` signs the key and refuses the stanza; the
second finds the key trusted and writes it. That is the cost of never leaving an
untrusted repo in `/etc/pacman.conf`, where it would break `pacman -Syu` for
every action on the machine, including the ones arch-lua did not run.

**files** (`lib/backends/files.lua`). Files are rendered text, hashed with
SHA-256. Missing → `write`. Different → `write`, after copying the old content
to `backups/<generation><path>`. Mode and owner are separate actions on the
same path so that a `chmod` does not rewrite the file. A path that is in the
previous generation but not in the new manifest is removed — unless its current
hash is not the one we wrote, in which case it is treated as yours: warned
about, backed up, left in place.

**users** (`lib/backends/users.lua`). Groups and users are created, never
deleted, because deleting an account or group can orphan files and nothing in
the manifest says "this machine has no other users". A target that cannot be
written gets a note and no actions: `useradd --root` chroots into the target,
chroot needs uid 0, so a `--root-dir` rehearsal as a normal user used to report
six failed `groupadd`/`useradd` lines for a permission the rehearsal never
needed. `Tools.canWriteAccounts` is the single place that decides, and a
`ARCH_LUA_TOOLPATH` (fake binaries) counts as writable, because those tools do
not chroot. Supplementary groups are
added one by one. A declared `hashedPasswordFile` becomes a `password` action
marked `blocked`: the secrets backend does not exist yet, and pretending an
account is converged when its password was never set would be worse than
failing.

**systemd** (`lib/backends/systemd.lua`). `systemctl is-enabled` for detection,
`daemon-reload` then `enable`/`disable` for execution, and `--root=DIR` appended
when the context is not the real root (enabling a unit of a directory-mounted
system). User units are planned and reported; they are enabled with
`systemctl --user` only when the context is the live root.

## Declaring a repository

```lua
archLua.repos = {
  ["chaotic-aur"] = {
    servers = { "https://cdn-mirror.chaotic.cx/$repo/$arch" },
    sigLevel = "Required DatabaseOptional",
    fingerprints = { "EF925EA60F33D0CB85C44AD13056513887B78AEB" },
    keyserver = "hkps://keyserver.ubuntu.com",
  },
};
```

`include = "/etc/pacman.d/chaotic-mirrorlist"` is the other way to name the
mirrors, for a machine that already maintains a mirrorlist file. `servers`
entries must contain `$repo`, because a URL that does not is a directory pacman
will look in and find nothing. `fingerprints` without a
`keyserver` is an evaluation error rather than a silent "trust nothing":
fetching the key is the step that makes the rest safe. `archLua.repos` and a
managed `files["/etc/pacman.conf"]` are mutually exclusive — one writes a block
into that file, the other replaces it, and two owners of one file is how a
config gets corrupted.

## The transaction

`Apply.transaction`:

1. takes the lock in `$runDir/lock` (`mkdir` is the atomic primitive; the pid is
   written inside; a lock whose pid is not alive — checked with `kill -0` **and**
   `ps -p`, because `kill -0` returns EPERM for root's processes — is broken
   with a note),
2. allocates `generation = max(existing) + 1`,
3. executes every action, collecting `applied` and `failed` with messages,
4. writes `generations/NNNN.json`.

Each record carries the structured detail `rollback` acts on — the path and
whether the file was created, the package list — not just the sentence in
`message`. Generations written before that existed lack the fields, and rollback
says so instead of guessing.

An action failure does not abort the rest: the remaining actions are still
independent, and the report plus the generation record are more useful with the
full picture than with the first error. The generation is `complete: false` if
anything failed, and only complete generations are used as the baseline for the
next diff — otherwise a half-applied change would look like the intended state.

One failure is called out in arch-lua's own words rather than pacman's: pacman
refuses to overwrite a file no package owns, and reports it — at the very end of
the transaction, after the download — as `pkg: /path exists in filesystem`. That
is usually a stray install (`npm -g`, `corepack enable`, a `curl | sh`), so the
report names every path, says where they plausibly came from, and offers the
deliberate way past it:

```
$ sudo arch-lua apply --overwrite '/usr/bin/pn*'
```

`--overwrite` is passed straight to pacman's `-S --overwrite`, and to the `-Syu`
that runs before it — a conflict can stop either stage, and the report says
which one failed. It takes a pacman glob, so quote it. Removing the files is
equally fine and needs no flag; either way pacman then owns the paths, and a
later run with no `--overwrite` sees them as installed rather than in the way.

```json
{
  "schema": 1, "generation": 4, "host": "desktop", "complete": true,
  "createdAt": "2026-12-31T10:22:31Z", "manifestHash": "b3d2…",
  "actions": [ { "backend": "files", "op": "write", "description": "create /etc/sway/config", "path": "/etc/sway/config", "created": true, "ok": true, "message": "created /etc/sway/config" } ],
  "backups": [ "/etc/sway/config" ],
  "versions": { "sway": "1.10-1" },
  "manifest": { "…": "the full desired state, so rollback needs no git checkout" }
}
```

## What the machine knows about itself

The repository is the *source*; the machine keeps the *result*. After every run
`apply` writes two files next to the config it just applied:

```
/etc/arch-lua/active.lua      host, generation, manifest hash, when, from where
/etc/arch-lua/manifest.json   the full applied manifest, pretty-printed
```

`active.lua` is real Lua, so anything can read it without a parser:

```lua
return {
  host = "desktop",
  generation = 3,
  manifestHash = "b3d2…",
  appliedAt = "2026-12-31T17:10:52Z",
  complete = true,
  repo = "/home/brahyan/arch-lua",
  manifestPath = "/etc/arch-lua/manifest.json",
}
```

```sh
$ arch-lua machine
desktop, generation 3 (complete), applied 2026-12-31T17:10:52Z, from /home/brahyan/arch-lua
```

Two properties are deliberate:

- These files are **not** part of the desired-state manifest. Their content
  carries the generation number, so declaring them would make every plan show a
  pending change forever. They are written after the generation is recorded, and
  the files backend never removes them.
- Writing them is **best effort**. A read-only `/etc` produces a note, not a
  failed apply: the system already changed, and this is a record of that, not a
  transaction participant.

`/etc/arch-lua/` holds nothing you edit by hand, and nothing is read from it to
build a plan — the repository stays the only input. It exists so a machine can
describe itself at 3 a.m. without your git checkout, and so `manifest.json` can
be diffed against the repo by an audit tool later (milestone 4).

## Rehearsing without root or pacman

```sh
arch-lua apply --root-dir /tmp/target --yes
```

Writes land under `/tmp/target`, the lock under `/tmp/target/run/arch-lua`, and
generations under `/tmp/target/var/lib/arch-lua`. If you also want to avoid
touching the host's package manager, put fake binaries on the path:

```sh
ARCH_LUA_TOOLPATH=/tmp/fakebin arch-lua apply --root-dir /tmp/target --yes
```

`tests/fixtures/fakebin/` holds the suite's versions: they keep state (installs
are remembered, `groupadd` writes the target's `/etc/group`, `systemctl enable`
records the unit), which is what makes a second `apply` a real idempotence test
rather than a coincidence.

## Limits, stated plainly

- **Not atomic.** No snapshots. If the machine dies mid-apply, the generation
  file records what had been done, and re-running converges.
- **AUR builds are unsandboxed** and use whatever helper is configured; the
  resolver can see them but cannot verify their contents.
- **Rollback restores files and, on request, package versions.** `arch-lua
  rollback` puts back the pre-images a generation saved; it does not restore
  accounts, units, or versions that the package cache no longer holds. See
  `docs/rollback.md` for what it refuses to pretend.
- **First-run package ordering is not transactional**: `-Syu` then `-S` is the
  correct order for Arch, not a guarantee that a mirror will not vanish.
- **A repository is a pointer, not a pin.** `archLua.repos` converges the
  stanza, the key and the database, so a package from chaotic-aur stops being a
  hidden precondition — but the repo is a rolling binary mirror. Two machines
  applying the same profile a week apart get different builds. Pinning versions
  needs the Arch Linux Archive (`archLua.inputs`), not a repo declaration.
- **`/etc` is only touched for paths you declare.** Files that Arch packages
  own are left alone; `apply` never rewrites a `pacman`-managed config behind
  the package database's back.
