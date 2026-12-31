-- lib/lock.lua -- arch-lua.lock, the flake.lock of this project.
--
-- Honest scope: a flake lock pins a *content* hash (narHash) because Nix can
-- fetch a source tree. Arch has no package set to fetch, so what we can pin
-- today is the *specification* of each input -- which repository snapshot, at
-- which date, with which helper. The digest therefore covers the input spec,
-- not the bytes it will eventually download. When input fetching lands
-- (roadmap milestone 4), each input gains a second, content digest and the
-- format stays compatible: `spec` + `digest`, plus `resolved` for fetched
-- sources.
--
-- What it buys you right now: a drifted input cannot silently change what
-- `plan` would do -- the lock check reports it.

local U = require("lib.util")
local Json = require("lib.json")
local Sha = require("lib.sha256")

local M = {}

M.FILE = "arch-lua.lock"
M.VERSION = 1

local function fail(fmt, ...)
  error("arch-lua: " .. string.format(fmt, ...), 0)
end

--- Digest of an input specification (canonical JSON, so key order is stable).
function M.digest(spec)
  return "sha256:" .. Sha.hex(Json.encode(spec))
end

--- Build a lock table from the entry file's `inputs`.
function M.build(inputs)
  inputs = inputs or {}
  if type(inputs) ~= "table" then
    fail("`inputs` in the entry file must be an attribute set")
  end
  local out = {}
  for _, name in ipairs(U.sortedKeys(inputs)) do
    local spec = inputs[name]
    if type(spec) ~= "table" or U.isNonEmptyArray(spec) then
      fail("input '%s' must be a table like { url = ..., date = ... }", tostring(name))
    end
    out[name] = {
      digest = M.digest(spec),
      spec = spec,
    }
  end
  return { version = M.VERSION, inputs = out }
end

function M.path(root)
  return root .. "/" .. M.FILE
end

--- Write the lock file only if its content would change.
-- Returns "created" | "overwritten" | "unchanged".
function M.sync(root, inputs)
  local lock = M.build(inputs)
  local content = Json.encode(lock, { indent = 2 }) .. "\n"
  local existing = (function()
    local f = io.open(M.path(root), "r")
    if not f then return nil end
    local c = f:read("a")
    f:close()
    return c
  end)()
  if existing == content then return "unchanged" end
  local path = M.path(root)
  local f, err = io.open(path, "w")
  if not f then fail("cannot write %s: %s", path, tostring(err)) end
  f:write(content)
  f:close()
  return existing and "overwritten" or "created"
end

--- Write the lock file. Returns path, lock table.
function M.write(root, inputs)
  local lock = M.build(inputs)
  local path = M.path(root)
  local f, err = io.open(path, "w")
  if not f then fail("cannot write %s: %s", path, tostring(err)) end
  f:write(Json.encode(lock, { indent = 2 }), "\n")
  f:close()
  return path, lock
end

--- Read the lock file. Returns lock, nil on success or nil, reason on failure.
function M.read(root)
  local path = M.path(root)
  local f = io.open(path, "r")
  if not f then return nil, "missing" end
  local content = f:read("a")
  f:close()
  local ok, decoded = pcall(Json.decode, content)
  if not ok then
    return nil, "unreadable (" .. tostring(decoded):gsub("^json:%s*", "") .. ")"
  end
  if type(decoded) ~= "table" or decoded.version ~= M.VERSION then
    return nil, string.format("unsupported lock version %s (expected %d)",
      tostring(type(decoded) == "table" and decoded.version or "?"), M.VERSION)
  end
  decoded.inputs = decoded.inputs or {}
  return decoded
end

--- Compare the lock against the entry file's current inputs.
-- Returns { status = "ok" | "missing" | "stale", stale = {...}, reason = ... }.
function M.check(root, inputs)
  local lock, reason = M.read(root)
  if not lock then
    return { status = "missing", reason = reason }
  end

  local expected
  local ok, err = pcall(function() expected = M.build(inputs).inputs end)
  if not ok then return { status = "stale", stale = { tostring(err) }, lock = lock } end

  local stale = {}
  for name, entry in pairs(expected) do
    local have = lock.inputs[name]
    if not have then
      stale[#stale + 1] = name .. " (not locked)"
    elseif have.digest ~= entry.digest then
      stale[#stale + 1] = name .. " (spec changed)"
    end
  end
  for name in pairs(lock.inputs) do
    if not expected[name] then stale[#stale + 1] = name .. " (no longer declared)" end
  end
  table.sort(stale)

  if #stale > 0 then
    return { status = "stale", stale = stale, lock = lock }
  end
  return { status = "ok", lock = lock }
end

--- One-line human summary of a check result.
function M.describe(result)
  if result.status == "ok" then
    local n = 0
    for _ in pairs(result.lock.inputs) do n = n + 1 end
    return string.format("%s is up to date (%d input%s)", M.FILE, n, n == 1 and "" or "s")
  elseif result.status == "missing" then
    return string.format("%s is %s", M.FILE, result.reason or "missing")
  end
  return string.format("%s is stale: %s", M.FILE, table.concat(result.stale or {}, ", "))
end

return M
