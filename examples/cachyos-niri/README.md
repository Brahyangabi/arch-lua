# example: a CachyOS + niri workstation

A complete profile for one machine, meant to be copied and edited rather than
read as documentation.

```
flake-or-init.lua           default host + host map
hosts/cachyos.lua           imports + this machine's overrides only
modules/base.lua            the option surface + what every Arch box needs
modules/packages.lua        the long tail, generated (see below)
modules/users.lua           the human account, groups, shell
modules/niri.lua            compositor packages + the ten KDL files
modules/shell.lua           zsh, kitty, the CLI replacements
modules/audio.lua           pipewire stack, effects, music
modules/gaming.lua          steam, gamescope, wine, launchers
modules/dev.lua             C/C++, rust, go, node, python, jvm, .NET, lua
modules/media.lua           mpv, vlc, obs, krita, yt-dlp
modules/web.lua             nginx/php/apache, off until web.enable = true
modules/files/niri/*.lua    one template per KDL file
```

## Use it

```sh
cp -r examples/cachyos-niri ~/cfg
cd ~/cfg

# 1. pull in what this machine actually has installed
arch-lua import-packages            # writes modules/packages.lua from pacman

# 2. see the diff, then rehearse it
arch-lua plan --diff
arch-lua apply --root-dir /tmp/rehearse --yes
cat /tmp/rehearse/home/$(whoami)/.config/niri/cfg/keybinds.kdl

# 3. for real
sudo arch-lua apply
```

`arch-lua` is not installed system-wide; call it through the repo
(`~/arch-lua/bin/arch-lua`), symlink it into `~/.local/bin`, or run the commands
from inside a profile directory that has its own copy.

## What to edit first

| you want to change | edit |
|---|---|
| packages you own | `modules/packages.lua` (delete lines) or the feature module |
| terminal, browser, gaps, keyboard layout | `niri.*` in `hosts/cachyos.lua` |
| a keybind | `modules/files/niri/keybinds.lua` |
| monitors | `niri.output` / `outputMode` / `outputScale` in the host (defaults: `eDP-1`, `1920x1080@060.049`, 1.2) |
| wallpapers | `~/.scripts/wofi/wallpaper` (noctalia owns the background here) |
| username | `USER`/`HOME` at the top of `modules/niri.lua` and `users.primary` |
| turn off a whole feature | `gaming.enable = false` in the host |

## The niri config

niri reads `~/.config/niri/config.kdl`, which includes nine files under
`cfg/` — the layout this machine already has. Every one of them is generated
from the options in `modules/base.lua`, so:

- the terminal in the keybind and the terminal package come from `niri.terminal`
- the keyboard layout appears in `config.kdl` *and* `input.kdl` from one option
- turning `niri.noctalia = false` drops the daemon and the panel keys, and the
  media/brightness keys fall back to `wpctl`/`playerctl`/`brightnessctl`
- turning `niri.enable = false` removes all ten files and their packages

Files under `~/.config` are written as root by `apply`, so `owner`/`group` are
set to the user; that is why the templates set them explicitly.

There are no wallpaper options: noctalia draws the background, and
`Mod+Shift+Return` opens its picker through `~/.scripts/wofi/wallpaper`. Adding
`swaybg` on top would put two things in charge of the same pixels.

The KDL is a transcription of the config that is running on this machine, not a
fresh opinion, so a diff against `~/.config/niri/` should be small. If it is
not, the template is wrong — fix it there.

## Package names

The lists are a starting point, not a mirror of the Arch repos: a package that
has been renamed or dropped will make `pacman -S` fail loudly, and the rest of
that one action will not run. `arch-lua import-packages` gives you the truth for
*your* machine — run it, then delete the lines you do not want to own.

`prune` stays `false`, so a package you leave out is never uninstalled; it just
stops being declared.

A package installed only as a *dependency* is treated as satisfied: the plan
promotes it with `pacman -D --asexplicit` instead of reinstalling it. So
"install N packages" really means N packages you do not have.

Two things deliberately not declared here: things you build yourself from a
directory in your home (a launcher, a script — that is not a package), and AUR
entries you have not verified exist under those exact names.

`modules/repos.lua` declares **chaotic-aur** because three media packages
(`qimgv-git`, `zen-browser-bin`, `helium-browser-bin`) are AUR builds that repo
already builds — declaring it turns "paru compiles them" into "pacman installs
them". `noctalia` is *not* one of them: it is in **[extra]**, a plain package
with nothing behind it but pacman.

```lua
archLua.repos = {
  ["chaotic-aur"] = {
    servers = { "https://cdn-mirror.chaotic.cx/$repo/$arch" },
    sigLevel = "Required DatabaseOptional",
    fingerprints = { "EF925EA60F33D0CB85C44AD13056513887B78AEB", ... },
    keyserver = "hkps://keyserver.ubuntu.com",
  },
};
```

`apply` imports and signs the master keys, writes the stanza as a marked block
in `/etc/pacman.conf`, and only then lets `pacman -Syu` read the new database.
On this machine the repo is already configured by hand, so the block is not
added — an existing `[chaotic-aur]` section is detected and left alone. Drop
the module and those three packages have to move back to `aurPackages`, where
`paru` builds them instead.

What this buys is *self-description*, not reproducibility: the same profile
applied next month installs different builds, because chaotic-aur is a rolling
binary mirror. Pinning would take `archLua.inputs` and the Arch Linux Archive.
