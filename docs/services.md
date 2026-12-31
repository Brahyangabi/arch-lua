# The services layer

NixOS's real power is not the language, it is `services.*`: ~20k modules, each
of which knows that turning one thing on means a package, a unit, a config
file, a user and a firewall port — and wires all of them together so you write
one line.

arch-lua has the mechanism those modules are built on, and 51 services.

```lua
services = {
  openssh   = { enable = true, port = 2222 },
  docker    = { enable = true, users = { "brahyan" } },
  syncthing = { enable = true },
};
```

`plan` expands that into what it actually means:

```
  packages    docker, openssh
  services    docker, openssh
  files       1 managed
    /etc/ssh/sshd_config.d/50-arch-lua.conf     132 B  0600 root:root
  users       1 user(s), 1 group(s)
              brahyan
              docker
  units       2 system, 0 user
              docker.socket, sshd.service
  changes     7 pending
    + install 2 package(s): docker, openssh
    + add group docker
    + add user brahyan
    + create /etc/ssh/sshd_config.d/50-arch-lua.conf (132 B)
    + enable unit docker.socket
    + enable unit sshd.service
```

Nothing new happens in the reconciler: the expansion happens in `lib/plan.lua`
*before* the manifest is built, so `apply`, `rollback`, `gc` and the generation
record all see ordinary packages, files, accounts and units. A service is not a
special kind of state, it is a shorthand for declaring it.

## What ships

51 definitions, defaults shown (every one of them is an option you can turn
off, and the `users` lists are empty unless you fill them):

| service | contributes |
|---|---|
| `apache` | `apache`; `httpd.service` |
| `avahi` | `avahi`, `nss-mdns`; `avahi-daemon.service` |
| `bluetooth` | `bluez`, `bluez-utils`; `bluetooth.service` |
| `bolt` | `bolt`; `bolt.service` |
| `caddy` | `caddy`; `caddy.service` |
| `chrony` | `chrony`; `chronyd.service` |
| `cockpit` | `cockpit`; `cockpit.socket` |
| `cronie` | `cronie`; `cronie.service` |
| `cups` | `cups`; `cups.socket`; lpadmin (group) |
| `docker` | `docker`, `docker-compose`; `docker.socket`; docker (group) |
| `earlyoom` | `earlyoom`; `earlyoom.service` |
| `fail2ban` | `fail2ban`; `fail2ban.service`; writes `/etc/fail2ban/jail.d/arch-lua.local` |
| `flatpak` | `flatpak` |
| `fstrim` | `fstrim.timer` |
| `fwupd` | `fwupd`; `fwupd-refresh.timer` |
| `gitea` | `gitea`; `gitea.service` |
| `grafana` | `grafana`; `grafana.service` |
| `iio-sensor-proxy` | `iio-sensor-proxy`; `iio-sensor-proxy.service` |
| `keyd` | `keyd`; `keyd.service` |
| `libvirtd` | `libvirt`, `qemu-desktop`; `libvirtd.service`; libvirt (group) |
| `mariadb` | `mariadb`; `mariadb.service` |
| `networkmanager` | `networkmanager`; `NetworkManager.service` |
| `nfs-server` | `nfs-utils`; `nfs-server.service` |
| `nftables` | `nftables`; `nftables.service` |
| `nginx` | `nginx`; `nginx.service` |
| `node-exporter` | `prometheus-node-exporter`; `prometheus-node-exporter.service` |
| `oomd` | `systemd-oomd.service` |
| `openssh` | `openssh`; `sshd.service`; writes `/etc/ssh/sshd_config.d/50-arch-lua.conf` |
| `paccache` | `pacman-contrib`; `paccache.timer` |
| `php-fpm` | `php-fpm`; `php-fpm.service` |
| `pipewire` | `pipewire`, `wireplumber`, `pipewire-pulse`, `pipewire-alsa`, `pipewire-jack` |
| `podman` | `podman` |
| `postgresql` | `postgresql`; `postgresql.service` |
| `power-profiles-daemon` | `power-profiles-daemon`; `power-profiles-daemon.service` |
| `prometheus` | `prometheus`; `prometheus.service` |
| `redis` | `redis`; `redis.service` |
| `reflector` | `reflector`; `reflector.timer` |
| `samba` | `samba`; `smb.service`; writes `/etc/samba/smb.conf` |
| `sddm` | `sddm`; `sddm.service` |
| `smartd` | `smartmontools`; `smartd.service` |
| `snapper` | `snapper`; `snapper-cleanup.timer`, `snapper-timeline.timer` |
| `syncthing` | `syncthing`; `syncthing@syncthing.service`; syncthing (user) |
| `tailscale` | `tailscale`; `tailscaled.service` |
| `thermald` | `thermald`; `thermald.service` |
| `tlp` | `tlp`; `tlp.service` |
| `udisks2` | `udisks2`; `udisks2.service` |
| `ufw` | `ufw`; `ufw.service` |
| `unbound` | `unbound`; `unbound.service` |
| `upower` | `upower`; `upower.service` |
| `zerotier-one` | `zerotier-one`; `zerotier-one.service` |
| `zram` | `zram-generator`; writes `/etc/systemd/zram-generator.conf` |

Each definition is one file in `lib/services/`, and each states the things it
cannot do as a warning rather than leaving you to discover them: the docker
group is root-equivalent, sshd with `PasswordAuthentication = false` refuses
every login until keys exist, `tailscaled` is enabled but not logged in,
mariadb and postgresql need one `initdb`, `smartd` ships with `DEVICESCAN`
commented out, ufw's policy is not a file arch-lua owns.

A definition's contributions are code, so they can be wrong. When one of them
throws, the error says which service and which contribution —
`services.samba.files: services.samba.shares.media has no 'path'` — rather than
`lib/services/samba.lua:11: attempt to concatenate a nil value`.

## Using it in a profile

The profile has to declare the option tree. One require and one line in
`modules/base.lua`:

```lua
local Services = require("lib.services")

return {
  options = {
    archLua = { ... },
    services = Services.optionDeclarations().services,
    files = { ... }, users = { ... }, systemd = { ... },
  },
  config = { ... },
}
```

With that tree, `services.dockr` and `services.docker.user` are rejected by the
option system itself, before anything is expanded, and the message lists the
siblings.

If your profile already has a `services.<name>` of its own — the bundled
example and every profile generated by `arch-lua init` have `services.sway` —
pass it in and it keeps working:

```lua
    services = Services.optionDeclarations({
      sway = { enable = { type = types.bool, default = true } },
    }).services,
```

A profile that declares `services = types.attrsOf(types.attrs)` instead needs no
change: the layer validates names, keys and types itself when it expands.

## Which names are whose

`services.<name>` is shared, exactly as it is in NixOS where every service *is*
a module. arch-lua only acts on names it has a definition for:

- a **built-in** name expands (see the table above);
- any **other** name is left alone — it is the profile's own feature module
  (`services.sway`, `services.mine`), and arch-lua does not touch it;
- a name **one edit away** from a built-in (`dockr`, `opensh`) produces a
  warning naming the likely typo, because silence there would look like success.

Profiles that want strictness should use `optionDeclarations()`, where the
option tree makes unknown names a hard error.

## Adding a service

One file, `lib/services/<name>.lua`, and one entry in `lib/services.lua`'s
`M.BUILTIN` list (kept sorted so the option tree and error messages are
reproducible):

```lua
local Services = require("lib.services")
local types = require("lib.types")

return {
  name = "docker",
  summary = "one line, shown by `arch-lua options`",
  options = {
    users = { type = types.listOf(types.str), default = {},
              description = "Users to add to the docker group." },
  },
  packages = { "docker" },              -- or function(v) return {...} end
  units = { "docker.socket" },
  groups = { docker = {} },
  users = function(v) return Services.groupMembers("docker", v.users) end,
  files = function(v) return { ["/etc/x.conf"] = { text = ..., mode = "0644" } } end,
  warnings = function(v) return { "..." } end,
}
```

Every contribution is a function of *that service's own option values* — a
definition never reads the rest of the config, which is what keeps it safe to
copy between machines and profiles.

## Limits, stated plainly

- **No restart on change.** The units a service enables are enabled, not
  restarted; a new unit file or a changed drop-in takes effect on the next
  reload or boot. `switch-to-configuration` equivalent is on the roadmap.
- **No firewall.** A service can know its port is unusual, but nothing here
  writes nftables rules, so `openssh` warning about a non-22 port is the most
  it can do.
- **Unit files are Arch's.** The backend converges enablement only; a service
  that needs its own unit writes it as a `files` entry (see
  `lib/services/syncthing.lua`, which uses the packaged template instead).
- **No secrets.** `tailscale up`, Syncthing's GUI password and `sshd` keys are
  manual until the age/sops backend lands. Each service says so in a warning.
- **51, not twenty thousand.** A definition is cheap, but a service that is
  wrong is worse than one that is missing: each of these was written against
  what Arch actually ships, and none of them pretends to configure the
  upstream application beyond its packaged defaults. Package-owned config
  files (`/etc/nginx/nginx.conf`, `/etc/caddy/Caddyfile`, `/etc/tlp.d`, …)
  are deliberately left to you, with a warning saying so — that is the line
  between "arch-lua configures this" and "arch-lua owns this".

## Deliberately not ported

The list above is what I could write against what Arch actually ships. These are
the ones I left out, and why — a service that half-works is worse than one that
is missing:

- **wireguard, openvpn.** `wg-quick` wants `PrivateKey = <base64>` inside the
  interface config, and a manifest that records a private key in the state
  directory is a leak with a nice UI. This belongs to the secrets work: declare
  the file, keep the key out of the manifest.
- **greetd.** `/etc/greetd/config.toml` is package-owned and greetd has no
  drop-in directory, so writing it would mean owning a file the package owns.
  Write that one by hand.
- **seatd.** The daemon is trivial to enable, but which group your account needs
  depends on your libseat setup, and I am not willing to guess that at you.
- **winbind / samba AD DC, mail (opensmtpd, postfix).** Both want a domain or a
  hostname, a database and a set of secrets before they do anything useful.
- **zfs, mdadm.** Arrays and pools are created outside the declarative path; a
  service definition would suggest arch-lua builds them, and it does not.
