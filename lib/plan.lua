-- lib/plan.lua -- turn a resolved config into a desired-state manifest.
--
-- The manifest is the contract between the evaluator and (later) the
-- reconciler. It is deliberately boring, sorted, and timestamp-free so the
-- same repo always produces the same bytes:
--
--   packages.explicit / packages.aur   what should be installed
--   files[]                             what /etc should contain (with hashes)
--   users / groups                      what accounts should exist
--   systemd                             which units should be enabled
--
-- Milestone 1 stops here: `plan` prints this, and nothing is installed,
-- written, or reloaded.

local U = require("lib.util")
local Json = require("lib.json")
local Sha = require("lib.sha256")
local Services = require("lib.services")

local M = {}

local FILE_KEYS = { text = true, mode = true, owner = true, group = true }

local function fail(fmt, ...)
  error("arch-lua: " .. string.format(fmt, ...), 0)
end

local function sortedUnique(list)
  local seen, out = {}, {}
  for _, v in ipairs(list) do
    if not seen[v] then
      seen[v] = true
      out[#out + 1] = v
    end
  end
  table.sort(out)
  return out
end

local function buildPackages(archLua, services)
  local explicit = archLua.packages or {}
  local aur = archLua.aurPackages or {}
  if services then
    local merged = {}
    for _, p in ipairs(explicit) do merged[#merged + 1] = p end
    for _, p in ipairs(services.packages) do merged[#merged + 1] = p end
    explicit = merged
    merged = {}
    for _, p in ipairs(aur) do merged[#merged + 1] = p end
    for _, p in ipairs(services.aurPackages) do merged[#merged + 1] = p end
    aur = merged
  end
  if U.isArray(aur) and #aur > 0 and archLua.allowAur == false then
    fail("archLua.aurPackages is set but archLua.allowAur is false")
  end
  local explicitSet = {}
  for _, p in ipairs(explicit) do explicitSet[p] = true end
  for _, p in ipairs(aur) do
    if explicitSet[p] then
      fail("package '%s' is listed in both archLua.packages and archLua.aurPackages%s", p,
        "\n  keep exactly one declaration; the other list is what pacman is told to use."
        .. "\n  on a system with an AUR mirror repo (chaotic-aur, CachyOS) the package comes"
        .. "\n  from pacman, so it belongs in archLua.packages."
        .. "\n  a generated modules/packages.lua repeats what the feature modules already"
        .. "\n  declare: re-run `arch-lua import-packages` (--force) after this change,"
        .. "\n  or delete the line from the generated file.")
    end
  end
  return {
    explicit = Json.array(sortedUnique(explicit)),
    aur = Json.array(sortedUnique(aur)),
    prune = archLua.prune and true or false,
  }
end

local REPO_KEYS = {
  servers = true, include = true, sigLevel = true,
  fingerprints = true, keyserver = true, origin = true,
}

--- Extra pacman repositories, as an attribute set of name -> spec.
--
-- Two shapes are accepted for the sources, and at least one is required:
--   servers = { "https://cdn.example/$repo/$arch" }   written as Server lines
--   include = "/etc/pacman.d/chaotic-mirrorlist"       written as an Include line
--
-- `fingerprints` is what makes an added repo safe: without a trusted key the
-- backend refuses to write the stanza, because an untrusted repo in
-- /etc/pacman.conf breaks every later `pacman -Syu`, not only ours.
local function buildRepos(repos)
  if repos == nil then return Json.array() end
  -- `{}` is ambiguous in Lua: an empty table is both "no repos" and "an empty
  -- list", and only the merged default ever looks like that
  if type(repos) ~= "table" or (next(repos) ~= nil and U.isArray(repos)) then
    fail("archLua.repos must be an attribute set of repo name -> spec")
  end
  local out = Json.array()
  for _, name in ipairs(U.sortedKeys(repos)) do
    local spec = repos[name]
    if type(name) ~= "string" or not name:match("^[%w@_+.-]+$") or name == "options" then
      fail("archLua.repos: %q is not a usable repo name", tostring(name))
    end
    if type(spec) ~= "table" or U.isArray(spec) then
      fail("archLua.repos.%q must be a table (see modules/repos.lua)", name)
    end
    for key in pairs(spec) do
      if not REPO_KEYS[key] then
        fail("archLua.repos.%q: unknown key '%s' (allowed: %s)", name, tostring(key),
          "servers, include, sigLevel, fingerprints, keyserver, origin")
      end
    end

    if spec.origin ~= nil and type(spec.origin) ~= "string" then
      fail("archLua.repos.%q.origin must be a string (where it is declared)", name)
    end

    local entry = { name = name, origin = spec.origin }

    if spec.servers ~= nil then
      if not U.isArray(spec.servers) or #spec.servers == 0 then
        fail("archLua.repos.%q.servers must be a non-empty list of URLs", name)
      end
      entry.servers = Json.array()
      for i, url in ipairs(spec.servers) do
        if type(url) ~= "string" or not url:match("^https?://%S+$") then
          fail("archLua.repos.%q.servers[%d] must be an http(s) URL, got %s",
            name, i, tostring(url))
        end
        if not url:find("$repo", 1, true) then
          fail("archLua.repos.%q.servers[%d] does not contain $repo; " ..
            "pacman would look for the packages in the wrong directory", name, i)
        end
        entry.servers[#entry.servers + 1] = url
      end
    end

    if spec.include ~= nil then
      if type(spec.include) ~= "string" or spec.include:sub(1, 1) ~= "/" then
        fail("archLua.repos.%q.include must be an absolute path", name)
      end
      entry.include = spec.include
    end
    if entry.servers == nil and entry.include == nil then
      fail("archLua.repos.%q needs `servers` or `include`", name)
    end

    if spec.sigLevel ~= nil then
      if type(spec.sigLevel) ~= "string" or spec.sigLevel == "" then
        fail("archLua.repos.%q.sigLevel must be a non-empty string", name)
      end
      entry.sigLevel = spec.sigLevel
    end

    if spec.fingerprints ~= nil then
      if not U.isArray(spec.fingerprints) or #spec.fingerprints == 0 then
        fail("archLua.repos.%q.fingerprints must be a non-empty list", name)
      end
      entry.fingerprints = Json.array()
      for i, fp in ipairs(spec.fingerprints) do
        if type(fp) ~= "string" or not fp:match("^%x+$") or (#fp ~= 16 and #fp ~= 40) then
          fail("archLua.repos.%q.fingerprints[%d] must be a 16 or 40 character hex key id",
            name, i)
        end
        entry.fingerprints[#entry.fingerprints + 1] = fp:upper()
      end
      if spec.keyserver == nil then
        fail("archLua.repos.%q.fingerprints needs `keyserver`: " ..
          "there is no universal default, and a key that is not fetched is a repo " ..
          "that cannot be trusted", name)
      end
    end
    if spec.keyserver ~= nil then
      if type(spec.keyserver) ~= "string" or spec.keyserver == "" then
        fail("archLua.repos.%q.keyserver must be a non-empty string", name)
      end
      if entry.fingerprints == nil then
        fail("archLua.repos.%q.keyserver has no effect without `fingerprints`", name)
      end
      entry.keyserver = spec.keyserver
    end

    out[#out + 1] = entry
  end
  return out
end

-- archLua.archiveDate ----------------------------------------------------
--
-- A rolling release has no version number, so "this machine is on 2026-11-01"
-- has to be a date: the Arch Linux Archive keeps every package that was ever
-- published, signed, under a dated copy of the repos. Pinning that date is the
-- closest Arch gets to pinning a package set, and it is a property of the
-- whole machine -- Arch does not support partial upgrades, so a date cannot
-- mean "these three packages".

local MONTH_DAYS = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

local function daysInMonth(month, year)
  if month == 2 and (year % 4 == 0 and (year % 100 ~= 0 or year % 400 == 0)) then
    return 29
  end
  return MONTH_DAYS[month]
end

local function buildArchiveDate(value)
  if value == nil or value == "" then return nil end
  if type(value) ~= "string" then
    fail("archLua.archiveDate must be a date string like \"2026-11-01\", got %s",
      type(value))
  end
  local year, month, day = value:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
  local reason
  if not year then
    reason = "it is not YYYY-MM-DD"
  else
    year, month, day = tonumber(year), tonumber(month), tonumber(day)
    if month < 1 or month > 12 then
      reason = string.format("month %d does not exist", month)
    elseif day < 1 or day > daysInMonth(month, year) then
      reason = string.format("%04d-%02d has no day %d", year, month, day)
    end
  end
  if reason then
    fail("archLua.archiveDate = %q: %s\n" ..
      "  write the date the snapshot was published, as YYYY-MM-DD " ..
      "(https://archive.archlinux.org/repos/)", value, reason)
  end
  return value
end

local function archiveServer(date)
  return "https://archive.archlinux.org/repos/"
    .. (date:gsub("%-", "/")) .. "/$repo/os/$arch"
end

local function archiveMirrorlist(date)
  return table.concat({
    "# Written by arch-lua: this machine's packages come from the Arch Linux",
    "# Archive at " .. date .. ", not from the moving mirrors.",
    "#",
    "# Change archLua.archiveDate in the profile (and run `arch-lua apply`),",
    "# not this file: apply rewrites it. Arch does not support partial",
    "# upgrades, so this date applies to every package in core, extra and",
    "# multilib at once.",
    "Server = " .. archiveServer(date),
  }, "\n") .. "\n"
end

local function buildFile(path, spec, origin)
  if type(path) ~= "string" or path:sub(1, 1) ~= "/" then
    fail("files: key %q must be an absolute path", tostring(path))
  end
  if path:find("%.%.") then
    fail("files: path '%s' must not contain '..'", path)
  end
  if type(spec) ~= "table" then
    fail("files.%q must be a table like { text = ..., mode = \"0644\" }", path)
  end
  for k in pairs(spec) do
    if not FILE_KEYS[k] then
      fail("files.%q: unknown key '%s' (allowed: text, mode, owner, group)",
        path, tostring(k))
    end
  end
  if spec.text == nil then
    fail("files.%q: `text` is required (this milestone only renders templates)", path)
  end
  if type(spec.text) ~= "string" then
    fail("files.%q: `text` must be a string (a function(cfg) thunk is resolved first)", path)
  end

  local text = spec.text
  if text ~= "" and text:sub(-1) ~= "\n" then text = text .. "\n" end

  local mode = spec.mode or "0644"
  if type(mode) ~= "string" or not mode:match("^0?[0-7][0-7][0-7]$") then
    fail("files.%q: `mode` must be an octal string like \"0644\", got %s",
      path, tostring(mode))
  end
  if #mode == 3 then mode = "0" .. mode end

  local owner = spec.owner or "root"
  local group = spec.group or "root"
  if type(owner) ~= "string" or owner == "" then
    fail("files.%q: `owner` must be a user name", path)
  end
  if type(group) ~= "string" or group == "" then
    fail("files.%q: `group` must be a group name", path)
  end
  if path:find(":") then
    fail("files.%q: put the group in `group`, not in the path", path)
  end

  return {
    path = path,
    mode = mode,
    owner = owner,
    group = group,
    bytes = #text,
    sha256 = Sha.hex(text),
    text = text,
    origin = origin,
  }
end

local function buildFiles(files, origin)
  if files == nil then return {} end
  if type(files) ~= "table" then
    fail("`files` must be an attribute set of path -> { text = ... }")
  end
  local out = Json.array()
  for _, path in ipairs(U.sortedKeys(files)) do
    out[#out + 1] = buildFile(path, files[path], origin)
  end
  return out
end

local function checkPkg(name, list, field)
  if list == nil then return end
  if not U.isArray(list) then
    fail("%s must be a list of names", field)
  end
  for i, v in ipairs(list) do
    if type(v) ~= "string" or v == "" then
      fail("%s[%d] must be a non-empty string", field, i)
    end
    if v:find("%s") then
      fail("%s[%d]: '%s' contains whitespace", field, i, v)
    end
  end
end

--- Accounts declared by a service and by the profile are the same person.
-- The profile wins on every field, except `groups`, which is a set of
-- memberships: a service adding `docker` must not drop `wheel`.
local function mergeAccounts(fromServices, fromConfig)
  local out = {}
  for name, entry in pairs(fromServices or {}) do
    out[name] = U.copy(entry.spec)
  end
  for name, spec in pairs(fromConfig or {}) do
    local base = out[name] or {}
    local merged = U.deepMerge(base, spec)
    local groups, seen = {}, {}
    for _, list in ipairs({ base.groups or {}, spec.groups or {} }) do
      for _, g in ipairs(list) do
        if not seen[g] then
          seen[g] = true
          groups[#groups + 1] = g
        end
      end
    end
    if #groups > 0 then merged.groups = groups end
    out[name] = merged
  end
  return out
end

--- Build the desired-state manifest from a resolved config.
-- Returns { manifest = <table>, hash = "<sha256 of encoded manifest>" }.
function M.build(config, opts)
  opts = opts or {}
  local archLua = config.archLua
  if type(archLua) ~= "table" then
    fail("config.archLua is missing: does the host import modules/base.lua?")
  end
  if type(archLua.hostName) ~= "string" or archLua.hostName == "" then
    fail("config.archLua.hostName must be set by the host module")
  end
  local warnings = {}
  if opts.host and archLua.hostName ~= opts.host then
    -- not an error: a host key is a flake-style selector, hostName is the
    -- machine name. But a mismatch usually means the wrong host was applied.
    warnings[#warnings + 1] = string.format(
      "host '%s' sets archLua.hostName = '%s' (they usually match)",
      opts.host, archLua.hostName)
  end

  checkPkg("archLua.packages", archLua.packages, "archLua.packages")
  checkPkg("archLua.aurPackages", archLua.aurPackages, "archLua.aurPackages")

  local users = config.users or {}
  local systemd = config.systemd or {}

  local function setting(value, fallback, what)
    if value == nil then return fallback end
    if type(value) ~= "string" or value == "" then
      fail("config.archLua.%s must be a non-empty string", what)
    end
    return value
  end

  local services = Services.expand(config.services)
  for _, w in ipairs(services.warnings) do
    warnings[#warnings + 1] = string.format("%s: %s", w.origin, w.message)
  end

  local archiveDate = buildArchiveDate(archLua.archiveDate)
  if archiveDate and config.files and config.files["/etc/pacman.d/mirrorlist"] ~= nil then
    fail("archLua.archiveDate and files[\"/etc/pacman.d/mirrorlist\"] both claim " ..
      "/etc/pacman.d/mirrorlist.\n" ..
      "  archiveDate writes that file so the date has an effect; a managed copy of it " ..
      "would fight the pin. Keep one of the two.")
  end

  local repos = buildRepos(archLua.repos)
  if #repos > 0 and config.files and config.files["/etc/pacman.conf"] ~= nil then
    fail("archLua.repos and files[\"/etc/pacman.conf\"] both claim /etc/pacman.conf.\n"..
      "  repos writes a marked block into that file and leaves the rest of it alone;\n"..
      "  a managed copy of the whole file would fight it. Keep one of the two.")
  end

  -- files: the profile's own, then the services'; the same path from both is
  -- a configuration mistake worth naming, not a merge order to guess at
  local files = buildFiles(config.files, "config.files")
  for _, path in ipairs(U.sortedKeys(services.files)) do
    local entry = services.files[path]
    for _, existing in ipairs(files) do
      if existing.path == path then
        fail("files and %s both declare %s\n  keep one of them", entry.origin, path)
      end
    end
    files[#files + 1] = buildFile(path, entry.spec, entry.origin)
  end
  if archiveDate then
    files[#files + 1] = buildFile("/etc/pacman.d/mirrorlist",
      { text = archiveMirrorlist(archiveDate), mode = "0644" }, "archLua.archiveDate")
    if #repos > 0 then
      local names = {}
      for _, repo in ipairs(repos) do names[#names + 1] = repo.name end
      warnings[#warnings + 1] = string.format(
        "archLua.archiveDate pins the Arch mirrorlist only: %s keep their own " ..
        "servers, so their packages move with those mirrors",
        table.concat(names, ", "))
    end
  end

  table.sort(files, function(a, b) return a.path < b.path end)

  local userSpecs = mergeAccounts(services.users, users.users)
  local groupSpecs = mergeAccounts(services.groups, users.groups)

  local unitSpecs = {}
  for unit in pairs(services.units) do unitSpecs[unit] = { enable = true } end
  for unit, spec in pairs(systemd.services or {}) do
    unitSpecs[unit] = U.deepMerge(unitSpecs[unit] or {}, spec)
  end
  local userUnitSpecs = {}
  for unit in pairs(services.userUnits) do userUnitSpecs[unit] = { enable = true } end
  for unit, spec in pairs((systemd.user or {}).services or {}) do
    userUnitSpecs[unit] = U.deepMerge(userUnitSpecs[unit] or {}, spec)
  end

  -- Which input pins this manifest was built from. They are part of the
  -- manifest (and therefore of its hash), so a generation records the commits
  -- it was evaluated with, not just the config that came out.
  local inputs
  if opts.inputs and next(opts.inputs) ~= nil then
    inputs = {}
    for _, name in ipairs(U.sortedKeys(opts.inputs)) do
      local pin = opts.inputs[name]
      inputs[name] = { kind = pin.kind, rev = pin.rev, sha256 = pin.sha256 }
    end
  end

  local manifest = {
    schema = 3,
    host = archLua.hostName,
    inputs = inputs,
    settings = {
      stateDir = setting(archLua.stateDir, "/var/lib/arch-lua", "stateDir"),
      runDir = setting(archLua.runDir, "/run/arch-lua", "runDir"),
      aurHelper = setting(archLua.aurHelper, "paru", "aurHelper"),
      archiveDate = archiveDate,
      keep = archLua.keepPackages or {},
    },
    packages = buildPackages(archLua, services),
    repos = repos,
    files = files,
    services = { enabled = Json.array(services.enabled) },
    users = {
      users = userSpecs,
      groups = groupSpecs,
    },
    systemd = {
      services = unitSpecs,
      userServices = userUnitSpecs,
    },
  }

  local encoded = Json.encode(manifest)
  return { manifest = manifest, hash = Sha.hex(encoded), warnings = warnings }
end

--- Human readable rendering of a manifest, for `arch-lua plan`.
-- opts.plan = a reconcile plan (adds a "changes" section)
-- opts.applied = true when this is a record of something that already happened
function M.render(result, opts)
  opts = opts or {}
  local m = result.manifest
  local out = {}

  local function line(fmt, ...)
    out[#out + 1] = string.format(fmt, ...)
  end

  local wrap = 74
  local function listLine(label, items)
    if #items == 0 then
      line("  %-11s (none)", label)
      return
    end
    local prefix = string.format("  %-11s ", label)
    local current = prefix
    for i, item in ipairs(items) do
      local piece = item .. (i < #items and "," or "")
      if #current + #piece + 1 > wrap and current ~= prefix then
        line("%s", current)
        current = string.rep(" ", #prefix) .. piece
      else
        current = current .. (current == prefix and "" or " ") .. piece
      end
    end
    line("%s", current)
  end

  line("arch-lua plan -- host %s", m.host)
  line("")

  local pkgs = m.packages.explicit
  listLine("packages", pkgs)
  if #m.packages.aur > 0 then
    listLine("aur", m.packages.aur)
  end
  local prune = m.packages.prune
  if opts.prune ~= nil then prune = opts.prune end
  local pruneText = prune and "yes (undeclared packages removed)" or "no (additive)"
  if m.packages.prune and opts.prune == false then
    pruneText = "no (additive: --no-remove for this run)"
  end
  line("  %-11s %s", "prune", pruneText)

  line("")
  if #m.repos == 0 then
    line("  %-11s (none)", "repos")
  else
    line("  %-11s %d declared", "repos", #m.repos)
    for _, repo in ipairs(m.repos) do
      local where = repo.include or (repo.servers[1] or "")
      local trusted = repo.fingerprints and ("key " .. repo.fingerprints[1]) or "no key declared"
      line("    %-24s %s  (%s)", repo.name, where, trusted)
    end
  end

  local archiveDate = m.settings and m.settings.archiveDate
  if archiveDate then
    line("  %-11s %s  (whole machine: pacman -Syyuu, downgrades allowed)",
      "snapshot", archiveDate)
  end

  local enabledServices = (m.services and m.services.enabled) or {}
  if #enabledServices > 0 then
    line("")
    listLine("services", enabledServices)
  end

  if m.inputs and next(m.inputs) ~= nil then
    line("")
    for _, name in ipairs(U.sortedKeys(m.inputs)) do
      local pin = m.inputs[name]
      local where = pin.rev and pin.rev:sub(1, 8) or (pin.sha256 or ""):sub(1, 19)
      line("  %-11s %s @ %s", "inputs", name, where)
    end
  end

  line("")
  if #m.files == 0 then
    line("  %-11s (none)", "files")
  else
    line("  files       %d managed", #m.files)
    local width = 0
    for _, f in ipairs(m.files) do
      if #f.path > width then width = #f.path end
    end
    if width > 48 then width = 48 end
    for _, f in ipairs(m.files) do
      line("    %-" .. width .. "s  %8s  %s %s:%s  %s",
        f.path, U.humanBytes(f.bytes), f.mode, f.owner, f.group, f.sha256:sub(1, 16))
    end
  end

  local userNames = U.sortedKeys(m.users.users)
  local groupNames = U.sortedKeys(m.users.groups)
  line("")
  line("  %-11s %d user(s), %d group(s)", "users", #userNames, #groupNames)
  if #userNames > 0 then listLine("", userNames) end
  if #groupNames > 0 then listLine("", groupNames) end

  local svcNames = U.sortedKeys(m.systemd.services)
  local userSvc = U.sortedKeys(m.systemd.userServices)
  line("")
  line("  %-11s %d system, %d user", "units", #svcNames, #userSvc)
  if #svcNames > 0 then listLine("", svcNames) end
  if #userSvc > 0 then listLine("", userSvc) end

  if opts.plan then
    line("")
    local actions = opts.plan.actions or {}
    if #actions == 0 then
      line("  %-11s none -- the system already matches this profile", "changes")
    else
      line("  %-11s %d pending", "changes", #actions)
      local Reconcile = require("lib.reconcile")
      for _, action in ipairs(actions) do
        local text = Reconcile.describe(action)
        if action.blocked then
          text = text .. "  (blocked: " .. tostring(action.reason) .. ")"
        end
        line("    + %s", text)
      end
    end
  end

  line("")
  line("  manifest    sha256:%s", result.hash)
  line("")
  if opts.note then
    line("  %s", opts.note)
  elseif opts.applied then
    line("  (applied)")
  else
    line("  (dry run: nothing was installed, written or reloaded)")
  end
  return table.concat(out, "\n")
end

return M
