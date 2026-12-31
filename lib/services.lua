-- lib/services.lua -- the services layer.
--
-- A profile that turns a service on should not have to remember which packages
-- it needs, which unit to enable, which group has to exist before the unit can
-- start, or where its configuration belongs. Those are facts about the
-- *service*, not about this machine, so they live in one place:
-- lib/services/<name>.lua.
--
--   services = {
--     openssh  = { enable = true, port = 2222 },
--     docker   = { enable = true, users = { "brahyan" } },
--     syncthing = { enable = true },
--   }
--
-- A definition is a table (see lib/services/docker.lua for the shape):
--
--   name, summary          identification
--   options.<key>          { type = types.*, default = ..., description = ... }
--   packages(v)            list of pacman packages
--   aurPackages(v)         list of AUR packages
--   files(v)               path -> { text, mode, owner, group }
--   units(v)               system units to enable
--   userUnits(v)           per-user units to enable
--   users(v)               account name -> spec (users backend)
--   groups(v)              group name -> spec
--   warnings(v)            things the service cannot do for you
--
-- Every contribution is a function of that service's own option values, so a
-- definition never reaches into the rest of the config. Expanding happens in
-- lib/plan.lua, after evaluation: the option tree stays the source of truth for
-- defaults and types, and the manifest stays the single contract with the
-- reconciler.
--
-- Nothing here is NixOS's `services.*` (20k modules wiring a package, a unit, a
-- firewall port and a user). It is the mechanism those modules are built on:
-- enough to add a service as one definition instead of five declarations, and
-- to say which of them is wrong when one is.

local U = require("lib.util")
local Types = require("lib.types")

local M = {}

-- Load order is fixed so the option tree, `options` output and error messages
-- are reproducible.
M.BUILTIN = {
  "apache",
  "avahi",
  "bluetooth",
  "bolt",
  "caddy",
  "chrony",
  "cockpit",
  "cronie",
  "cups",
  "docker",
  "earlyoom",
  "fail2ban",
  "flatpak",
  "fstrim",
  "fwupd",
  "gitea",
  "grafana",
  "iio-sensor-proxy",
  "keyd",
  "libvirtd",
  "mariadb",
  "networkmanager",
  "nfs-server",
  "nftables",
  "nginx",
  "node-exporter",
  "oomd",
  "openssh",
  "paccache",
  "php-fpm",
  "pipewire",
  "podman",
  "postgresql",
  "power-profiles-daemon",
  "prometheus",
  "redis",
  "reflector",
  "samba",
  "sddm",
  "smartd",
  "snapper",
  "syncthing",
  "tailscale",
  "thermald",
  "tlp",
  "udisks2",
  "ufw",
  "unbound",
  "upower",
  "zerotier-one",
  "zram",
}

local registry = nil

local function load()
  if registry then return registry end
  registry = {}
  for _, name in ipairs(M.BUILTIN) do
    local def = require("lib.services." .. name)
    if def.name ~= name then
      error(string.format(
        "arch-lua: lib/services/%s.lua declares name = %q; the file name and the service name must match",
        name, tostring(def.name)), 0)
    end
    registry[name] = def
  end
  return registry
end

function M.names()
  load()
  return M.BUILTIN
end

function M.get(name)
  return load()[name]
end

-- "did you mean" ---------------------------------------------------------

local function distance(a, b)
  local d = {}
  for i = 0, #a do d[i] = { [0] = i } end
  for j = 0, #b do d[0][j] = j end
  for i = 1, #a do
    for j = 1, #b do
      local cost = a:sub(i, i) == b:sub(j, j) and 0 or 1
      d[i][j] = math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
    end
  end
  return d[#a][#b]
end

local function closest(word, candidates)
  local best, bestScore = nil, math.huge
  for _, candidate in ipairs(candidates) do
    local score = distance(word:lower(), candidate:lower())
    if score < bestScore then best, bestScore = candidate, score end
  end
  if best and bestScore <= math.max(1, math.floor(#word / 3)) then return best end
  return nil
end

local function didYouMean(word, candidates)
  local guess = closest(word, candidates)
  if not guess then return "" end
  return string.format("\n  did you mean '%s'?", guess)
end

-- Binding a definition to given values ------------------------------------

--- The message without Lua's position prefix, and without a second
--- "arch-lua:" from a definition that already raised a deliberate error.
local function cleanError(err)
  local text = tostring(err)
  if text:match("^arch%-lua: ") then
    return text:sub(11)
  end
  return (text:gsub("^.-:%d+: ", ""))
end

--- Call one of a definition's contributions.
--
-- A definition is data, but its contributions are code, and code in a
-- definition can be wrong. A raw Lua error from here ("lib/services/samba.lua:11:
-- attempt to concatenate a nil value") says nothing about which service and
-- which contribution, so every crash is reported as `services.<name>.<key>`.
local function materialize(name, key, what, value, v)
  if value == nil then return nil end
  local result
  if type(value) == "function" then
    local ok, res = pcall(value, v)
    if not ok then
      error(string.format("arch-lua: services.%s.%s: %s", name, key, cleanError(res)), 0)
    end
    result = res
  else
    result = value
  end
  if result == nil then return nil end
  if what == "list" then
    if not U.isArray(result) then
      error(string.format("arch-lua: services.%s.%s must be a list", name, key), 0)
    end
  elseif type(result) ~= "table" then
    error(string.format("arch-lua: services.%s.%s must be a table", name, key), 0)
  end
  return result
end

--- Defaults for a service's own options, then the values the profile gave.
local function valuesFor(def, given)
  local v = {}
  for key, decl in pairs(def.options or {}) do
    if given[key] ~= nil then
      v[key] = given[key]
    else
      v[key] = decl.default
    end
  end
  return v
end

local function validate(name, def, given)
  for _, key in ipairs(U.sortedKeys(given)) do
    if key == "enable" then
      if type(given.enable) ~= "boolean" then
        error(string.format("arch-lua: services.%s.enable must be true or false, got %s",
          name, type(given.enable)), 0)
      end
    elseif def.options == nil or def.options[key] == nil then
      local known = { "enable" }
      for k in pairs(def.options or {}) do known[#known + 1] = k end
      table.sort(known)
      error(string.format(
        "arch-lua: services.%s has no option '%s'%s\n  services.%s takes: %s\n  the definition is lib/services/%s.lua",
        name, key, didYouMean(key, known), name, table.concat(known, ", "),
        name), 0)
    else
      local decl = def.options[key]
      local err = decl.type.check(given[key])
      if err then
        error(string.format("arch-lua: services.%s.%s: %s", name, key, err), 0)
      end
    end
  end
end

--- Expand `config.services` into contributions the manifest can absorb.
-- Returns a table with lists/maps plus `enabled` and `warnings`; errors on
-- anything it cannot act on, naming the service.
function M.expand(services)
  local out = {
    enabled = {},
    packages = {},
    aurPackages = {},
    files = {},        -- path -> { spec = , origin = }
    units = {},        -- unit -> origin
    userUnits = {},
    users = {},        -- name -> { spec = , origin = }
    groups = {},
    warnings = {},     -- { message = , origin = }
  }
  if services == nil then return out end
  if type(services) ~= "table" or U.isArray(services) then
    error("arch-lua: `services` must be an attribute set of service name -> { enable = true }", 0)
  end

  local defs = load()
  for _, name in ipairs(U.sortedKeys(services)) do
    local def = defs[name]
    if not def then
      -- `services.<name>` is also how a profile names its own feature modules
      -- (the bundled example does exactly that: services.sway). An unknown name
      -- is therefore the profile's business, not an error. A name one edit away
      -- from a built-in is almost certainly a typo, and silence would make it
      -- look like it had worked.
      local guess = closest(name, M.BUILTIN)
      if guess then
        out.warnings[#out.warnings + 1] = {
          origin = "services." .. name,
          message = string.format(
            "there is no built-in service called '%s' (did you mean '%s'?); "
            .. "nothing was added for it", name, guess),
        }
      end
    else
      M.expandOne(def, name, services[name], out)
    end
  end

  table.sort(out.enabled)
  return out
end

--- One service, expanded into `out`. Split out so the loop above stays about
-- names and this part stays about contributions.
function M.expandOne(def, name, given, out)
  if type(given) ~= "table" or U.isArray(given) then
    error(string.format(
      "arch-lua: services.%s must be a table, e.g. { enable = true }", name), 0)
  end

  validate(name, def, given)

  -- An unknown key is an error even when the service is off: a typo that
  -- silently does nothing is the failure mode this layer exists to remove.
  if given.enable == true then
    local origin = "services." .. name
    local v = valuesFor(def, given)
    out.enabled[#out.enabled + 1] = name

    for _, p in ipairs(materialize(name, "packages", "list", def.packages, v) or {}) do
      out.packages[#out.packages + 1] = p
    end
    for _, p in ipairs(materialize(name, "aurPackages", "list", def.aurPackages, v) or {}) do
      out.aurPackages[#out.aurPackages + 1] = p
    end
    for _, unit in ipairs(materialize(name, "units", "list", def.units, v) or {}) do
      if out.units[unit] and out.units[unit] ~= origin then
        error(string.format(
          "arch-lua: %s and %s both enable %s\n  keep one of them, or set the unit yourself under systemd.services",
          out.units[unit], origin, unit), 0)
      end
      out.units[unit] = origin
    end
    for _, unit in ipairs(materialize(name, "userUnits", "list", def.userUnits, v) or {}) do
      out.userUnits[unit] = origin
    end
    for path, spec in pairs(materialize(name, "files", "map", def.files, v) or {}) do
      if out.files[path] then
        error(string.format(
          "arch-lua: %s and %s both write %s\n  a service should own its own paths; keep one of them",
          out.files[path].origin, origin, path), 0)
      end
      out.files[path] = { spec = spec, origin = origin }
    end
    for user, spec in pairs(materialize(name, "users", "map", def.users, v) or {}) do
      out.users[user] = { spec = spec, origin = origin }
    end
    for group, spec in pairs(materialize(name, "groups", "map", def.groups, v) or {}) do
      out.groups[group] = { spec = spec, origin = origin }
    end
    for _, message in ipairs(materialize(name, "warnings", "list", def.warnings, v) or {}) do
      out.warnings[#out.warnings + 1] = { message = message, origin = origin }
    end
  end
end

--- The option tree a profile gets by importing the services layer.
--
--   local Services = require("lib.services")
--   return { options = Services.optionDeclarations(), config = { ... } }
--
-- Repos that instead declare `services = types.attrsOf(types.attrs)` still
-- work: expand() validates names, keys and types itself.
-- `extra` is how a profile keeps its own `services.<name>` in the same tree:
--   options = Services.optionDeclarations({ sway = { enable = { type = types.bool } } })
function M.optionDeclarations(extra)
  local tree = {}
  for _, name in ipairs(M.BUILTIN) do
    local def = load()[name]
    local spec = {
      enable = {
        type = Types.bool, default = false,
        description = def.summary,
      },
    }
    for key, decl in pairs(def.options or {}) do
      if spec[key] then
        error(string.format("arch-lua: lib/services/%s.lua declares '%s' twice", name, key), 0)
      end
      spec[key] = decl
    end
    tree[name] = spec
  end
  for name, spec in pairs(extra or {}) do
    if tree[name] then
      error(string.format(
        "arch-lua: optionDeclarations: '%s' is a built-in service; pass extra options under another name",
        name), 0)
    end
    tree[name] = spec
  end
  return { services = tree }
end

--- "Add these users to this group", the one thing two services have in common.
function M.groupMembers(group, users)
  local out = {}
  for _, user in ipairs(users or {}) do
    out[user] = { groups = { group } }
  end
  return out
end

return M
