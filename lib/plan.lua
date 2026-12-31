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

local function buildPackages(archLua)
  local explicit = archLua.packages or {}
  local aur = archLua.aurPackages or {}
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

  local manifest = {
    schema = 1,
    host = archLua.hostName,
    settings = {
      stateDir = setting(archLua.stateDir, "/var/lib/arch-lua", "stateDir"),
      runDir = setting(archLua.runDir, "/run/arch-lua", "runDir"),
      aurHelper = setting(archLua.aurHelper, "paru", "aurHelper"),
      keep = archLua.keepPackages or {},
    },
    packages = buildPackages(archLua),
    files = buildFiles(config.files, "config.files"),
    users = {
      users = users.users or {},
      groups = users.groups or {},
    },
    systemd = {
      services = (systemd.services or {}),
      userServices = ((systemd.user or {}).services or {}),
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
      for _, action in ipairs(actions) do
        line("    + %s", require("lib.reconcile").describe(action))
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
