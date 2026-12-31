# How `rollback` works

`apply` writes a generation for every run: what was desired, what was done, the
size and hash of every file it touched, and the package versions at the time.
`rollback` is the other direction — it puts back what a generation replaced.

```
arch-lua rollback            # undo the newest generation
arch-lua rollback 3          # undo everything newer than 0003
arch-lua rollback --dry-run  # show it, change nothing
arch-lua rollback --packages # also restore package versions from the cache
```

`rollback` with no argument reverts the newest generation. `rollback N` reverts
every generation newer than `N`, so the machine ends up as it was run after `N`
applied. `N = 0` is "before the first apply".

Nothing about this needs the repository: if the profile no longer evaluates at
all — a broken `hosts/…lua`, which is exactly when you reach for rollback — the
command says so and works from `/var/lib/arch-lua` instead.

## What it puts back

Files, from the backups the apply saved before overwriting them:

```
/var/lib/arch-lua/backups/0004/etc/niri/config.kdl   <- the content before 0004
```

Two things follow from that layout. A file that the generation **created** has
no pre-image, so it is *removed* — but only if it still holds the bytes the
apply wrote (`sha256` from that generation's manifest); edit it by hand and it
is left in place with a note. A file whose backup has been deleted cannot be
restored, and the report says which path and which generation, then exits
non-zero instead of pretending.

Package versions are **opt-in** (`--packages`). The generation records
`pacman -Q`, so the difference against the target is exact — but a single
`pacman -Syu` inside a generation can move hundreds of versions, and undoing a
config file should not quietly downgrade half the system. With `--packages`,
each version that differs is reinstalled from `/var/cache/pacman/pkg` with one
`pacman -U --noconfirm`. A version that is no longer in the cache is named —
`cannot go back on foo: 1.2-3 is not in /var/cache/pacman/pkg (installed: 1.3-1)`
— and the exit code is non-zero, because the rollback was not whole. Packages
installed since the target are never removed by a rollback; the report lists
them as still installed.

Accounts and systemd units are **not** rolled back. Their prior state was never
recorded, so there is nothing honest to restore; the report says so on every
run rather than leaving you to assume it happened.

## A rollback is itself a generation

Before a path is restored or removed, its current content is saved under the new
generation's backup directory. So:

```
arch-lua rollback      # 0005 undone; generation 0006 records the undo
arch-lua rollback      # 0006 undone; back where 0005 left you
```

The new generation carries the target's manifest hash and manifest, so it is a
valid baseline: `apply` after a rollback plans the changes that would take the
machine back to what the profile asks for, rather than re-installing everything
or trusting a half-applied state.

## Exit codes

| code | meaning |
|---|---|
| 0 | everything recorded was put back |
| 1 | something could not be put back (named in the output), or the rollback itself failed, or confirmation was declined |

`--json` emits the same plan/result as a table: `restore`, `remove`,
`downgrade`, `reinstall`, `cannotGoBack`, `missingBackups`, `changedPackages`.

## Why not snapshots

The same reason `apply` has no `--atomically`: a snapshot backend (btrfs, zfs,
LVM) would make rollback trivially complete, but it cannot be *required* — most
installs are ext4 on a single partition, and a tool that only works on one
filesystem is not a tool you can hand to someone. The generation record is the
portable floor; a snapshot backend can be added behind the same command later,
and it must never become a dependency.

## Limits, stated plainly

- **Package versions only go back as far as the cache.** `/var/cache/pacman/pkg`
  is a cache: `pacman -Sc` empties it. Restoring an older version then needs the
  Arch Linux Archive, which is an input pin, not a rollback.
- **The file set is what arch-lua wrote.** A rollback does not restore a file
  that was changed outside the tool, and does not know about files a package
  installed.
- **Generations are ordered by number, not by time.** Two machines sharing a
  state directory would interleave; the lock in `/run/arch-lua` prevents that
  from happening concurrently, and nothing saner is claimed.
- **Backups accumulate until `gc` runs.** One copy of every file each apply
  replaced, per generation; see below.

## Forgetting generations

`/var/lib/arch-lua` grows one directory per apply, and nothing removes them on
its own:

```
arch-lua gc --dry-run         # what would go
arch-lua gc                   # keep the last 10, ask first
arch-lua gc --keep 3 --yes    # keep the last 3
```

Three rules, in order of how much they cost you if broken:

1. **The newest complete generation is always kept**, even when `--keep` puts it
   outside the window. It is the baseline the next `apply` diffs against, so
   forgetting it would make the next plan look like a fresh machine — every
   file "created", every package "installed".
2. A generation file and its `backups/` directory are removed together, or not
   at all; `gc` builds both paths from a generation number and refuses anything
   that does not look like `<stateDir>/backups/NNNN`.
3. A `backups/NNNN` with no generation file — a run killed between the two
   writes — is removed and reported as orphaned, not silently left behind.

`gc --json` and `--dry-run` work like the rest of the CLI. The bytes reported
are what `du -sb` measured before removal; a generation that replaced no files
contributes zero rather than "unknown".

What protects the generations on their own: `apply` takes the lock in
`/run/arch-lua`, and `gc` takes the same one, so a cleanup cannot race a
converge.

### If storage is actually the problem

Config files are small — a hundred generations of `/etc` is a few megabytes.
The things that fill an Arch disk are elsewhere:

```
pacman -Sc                    # the package cache: the real hog, and the one
                              # `rollback --packages` reads from
journalctl --vacuum-size=200M
paccache -rk2                 # keep two versions of each cached package
```

`pacman -Sc` and `rollback --packages` pull in opposite directions: the cache
is what makes a version downgrade possible. `paccache -rk2` is the usual middle
ground — it keeps enough history for a rollback and drops the rest.
