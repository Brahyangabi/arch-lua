-- lib/lock.lua -- arch-lua.lock, the flake.lock of this project.
--
-- A flake lock pins a *content* hash (narHash) because Nix can fetch a source
-- tree. So can we, now, for the inputs that are source trees: `path:` and
-- `git+`/`github:` inputs are fetched by lib/inputs.lua into a cache, and each
-- lock entry gets a `resolved` table with the commit that was checked out and
-- a digest of the bytes that came back:
--
--   "shared": {
--     "digest":   "sha256:…",          -- of the *specification* (drift check)
--     "spec":     { "url": "github:owner/shared", "rev": "main" },
--     "resolved": {
--       "kind":   "git",
--       "rev":    "3f2a1bc…",          -- the commit `rev` pointed at
--       "sha256": "sha256:…",          -- of the tree, content only
--       "url":    "https://github.com/owner/shared.git"
--     }
--   }
--
-- An input that is not a source tree (an Arch mirror, say) has no `resolved`:
-- it is pinned by its specification alone, and `arch-lua flake` says so rather
-- than implying otherwise. The format stays at version 1, because `resolved`
-- is additive: an older lock simply has none, which reads as "not fetched yet".

local U = require("lib.util")
local Json = require("lib.json")
local Sha = require("lib.sha256")
local Inputs = require("lib.inputs")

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
-- `resolved` (optional) is name -> { kind, rev, sha256, url } from lib/inputs.lua.
function M.build(inputs, resolved)
  inputs = inputs or {}
  resolved = resolved or {}
  if type(inputs) ~= "table" then
    fail("`inputs` in the entry file must be an attribute set")
  end
  local out = {}
  for _, name in ipairs(U.sortedKeys(inputs)) do
    local spec = inputs[name]
    if type(spec) ~= "table" or U.isNonEmptyArray(spec) then
      fail("input '%s' must be a table like { url = ..., date = ... }", tostring(name))
    end
    local entry = {
      digest = M.digest(spec),
      spec = spec,
    }
    local r = resolved[name]
    if r then
      entry.resolved = {
        kind = r.kind,
        rev = r.rev,
        sha256 = r.sha256,
        url = r.url,
      }
    end
    out[name] = entry
  end
  return { version = M.VERSION, inputs = out }
end

function M.path(root)
  return root .. "/" .. M.FILE
end

--- Write the lock file only if its content would change.
-- Returns "created" | "overwritten" | "unchanged".
function M.sync(root, inputs, resolved)
  local lock = M.build(inputs, resolved)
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
function M.write(root, inputs, resolved)
  local lock = M.build(inputs, resolved)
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

  -- Declared, locked, and still not fetched: the spec is pinned but the bytes
  -- are not. That is a state worth naming, not an error: an Arch mirror input
  -- is never fetchable and never needs fetching.
  local unfetched = {}
  for name in pairs(expected) do
    local entry = lock.inputs[name]
    local okParse, parsed = pcall(Inputs.parse, name, inputs[name])
    if entry and okParse and Inputs.fetchable(parsed) and not entry.resolved then
      unfetched[#unfetched + 1] = name
    end
  end
  table.sort(unfetched)

  if #stale > 0 then
    return { status = "stale", stale = stale, unfetched = unfetched, lock = lock }
  end
  return { status = "ok", unfetched = unfetched, lock = lock }
end

--- One-line human summary of a check result.
function M.describe(result)
  if result.status == "ok" then
    local n = 0
    for _ in pairs(result.lock.inputs) do n = n + 1 end
    local text = string.format("%s is up to date (%d input%s)",
      M.FILE, n, n == 1 and "" or "s")
    if result.unfetched and #result.unfetched > 0 then
      text = text .. ", " .. #result.unfetched .. " not fetched"
    end
    return text
  elseif result.status == "missing" then
    return string.format("%s is %s", M.FILE, result.reason or "missing")
  end
  return string.format("%s is stale: %s", M.FILE, table.concat(result.stale or {}, ", "))
end

return M
