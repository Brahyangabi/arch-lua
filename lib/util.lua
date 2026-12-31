-- lib/util.lua -- small, dependency-free helpers shared by the engine.
--
-- Nothing in here knows about options or NixOS semantics; it is the bottom
-- layer and must not require() anything from lib/ except itself.

local M = {}

local type, pairs, ipairs, tostring, error, select = type, pairs, ipairs, tostring, error, select
local concat = table.concat
local format = string.format

--- Raise an error with a formatted message, blaming the caller's caller.
-- level is relative to errorf itself, matching the usual `error(msg, lvl)`.
function M.errorf(level, fmt, ...)
  error(format(fmt, ...), (level or 1) + 1)
end

--- Structural equality for plain data (no cycles, no metatables consulted).
function M.deepEqual(a, b)
  if a == b then return true end
  local ta, tb = type(a), type(b)
  if ta ~= tb then return false end
  if ta ~= "table" then return false end
  for k, v in pairs(a) do
    if not M.deepEqual(v, b[k]) then return false end
  end
  for k in pairs(b) do
    if a[k] == nil then return false end
  end
  return true
end

--- Deep copy of plain data. Functions and userdata are copied by reference.
function M.copy(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, val in pairs(v) do out[k] = M.copy(val) end
  return out
end

--- True if `t` is a table whose keys are exactly 1..n (an array).
function M.isArray(t)
  if type(t) ~= "table" then return false end
  local n = 0
  for k in pairs(t) do
    if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then return false end
    if k > n then n = k end
  end
  for i = 1, n do
    if t[i] == nil then return false end
  end
  return true, n
end

--- True only for a table with at least one array key. An empty table is
-- ambiguous in Lua, so callers that must distinguish (option type checks)
-- use this instead of isArray.
function M.isNonEmptyArray(t)
  local ok, n = M.isArray(t)
  return ok and n > 0
end

--- Keys of `t` as an array, sorted deterministically.
-- Numbers sort numerically before strings, which sort bytewise.
function M.sortedKeys(t)
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b)
    local ta, tb = type(a), type(b)
    if ta ~= tb then return ta < tb end
    if ta == "number" or ta == "string" then return a < b end
    return tostring(a) < tostring(b)
  end)
  return keys
end

--- Recursive merge of attribute sets: values in `b` win over `a`.
-- Nested tables are merged; anything else is replaced.
function M.deepMerge(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return b end
  local out = {}
  for k, v in pairs(a) do out[k] = v end
  for k, v in pairs(b) do
    if type(out[k]) == "table" and type(v) == "table"
       and not M.isArray(out[k]) and not M.isArray(v) then
      out[k] = M.deepMerge(out[k], v)
    else
      out[k] = v
    end
  end
  return out
end

-- A path element needs quoting unless it looks like a plain identifier.
-- Option names like `/etc/sway/config` must be rendered as files."/etc/...".
local BARE_KEY = "^[%a_][%w_%-]*$"

function M.quoteKey(k)
  k = tostring(k)
  if k:match(BARE_KEY) then return k end
  return '"' .. k:gsub('\\', '\\\\'):gsub('"', '\\"') .. '"'
end

--- Render an option path (array of keys) as `a.b."/etc/x".c`.
function M.pathString(path)
  local parts = {}
  for i = 1, #path do parts[i] = M.quoteKey(path[i]) end
  return concat(parts, ".")
end

--- Split a dotted path string such as `services.sway.enable` into keys.
-- Quoted segments are honoured so `files."/etc/x".text` round-trips.
function M.splitPath(s)
  local parts, buf, i, n = {}, {}, 1, #s
  local function flush()
    if #buf > 0 then parts[#parts + 1] = concat(buf); buf = {} end
  end
  while i <= n do
    local c = s:sub(i, i)
    if c == '"' or c == "'" then
      local q, j, seg = c, i + 1, {}
      while j <= n do
        local d = s:sub(j, j)
        if d == "\\" and j < n then
          seg[#seg + 1] = s:sub(j + 1, j + 1); j = j + 2
        elseif d == q then
          break
        else
          seg[#seg + 1] = d; j = j + 1
        end
      end
      if j > n then M.errorf(3, "unterminated quote in path %q", s) end
      buf[#buf + 1] = concat(seg)
      i = j + 1
    elseif c == "." then
      flush(); i = i + 1
    else
      buf[#buf + 1] = c; i = i + 1
    end
  end
  flush()
  return parts
end

--- Quote a string for /bin/sh.
function M.shellQuote(s)
  s = tostring(s)
  if s:match("^[%w%-%._/+=:,@%%]+$") then return s end
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

--- Collapse '.', '..' and duplicate separators in an absolute path.
function M.normalizePath(p)
  local absolute = p:sub(1, 1) == "/"
  local parts = {}
  for seg in p:gmatch("[^/]+") do
    if seg == ".." then
      if #parts > 0 then parts[#parts] = nil end
    elseif seg ~= "." then
      parts[#parts + 1] = seg
    end
  end
  local out = table.concat(parts, "/")
  if absolute then return "/" .. out end
  return out ~= "" and out or "."
end

--- Resolve `p` against `base` into an absolute, normalised path.
function M.absPath(base, p)
  if p:sub(1, 1) == "/" then return M.normalizePath(p) end
  return M.normalizePath(base .. "/" .. p)
end

--- Human readable byte count, used by `plan`.
function M.humanBytes(n)
  local units = { "B", "KiB", "MiB", "GiB" }
  local i = 1
  while n >= 1024 and i < #units do n = n / 1024; i = i + 1 end
  if i == 1 then return format("%d %s", n, units[i]) end
  return format("%.1f %s", n, units[i])
end

--- Normalise a Lua chunk source (`@path` or a string) to a plain path.
function M.sourcePath(source)
  if type(source) ~= "string" then return nil end
  if source:sub(1, 1) == "@" then return source:sub(2) end
  return nil
end

--- Absolute -> repo-relative, for readable origins. Absolute paths outside
-- the repo are returned unchanged.
function M.relativeTo(root, abs)
  if not abs then return "?" end
  if root and abs:sub(1, #root + 1) == root .. "/" then
    return abs:sub(#root + 2)
  end
  return abs
end

--- Strip a trailing newline (used when rendering file templates).
function M.chomp(s)
  return (s:gsub("\n$", ""))
end

--- Sort an array of strings in place, returning it.
function M.sortStrings(t)
  table.sort(t)
  return t
end

return M
