-- lib/lib.lua -- the `lib` namespace available inside modules.
--
-- Two jobs:
--   1. wrapper constructors (mkIf, mkDefault, mkForce, mkBefore, ...) that the
--      flattener turns into priority/condition metadata instead of values
--   2. the usual NixOS-flavoured pure helpers, so muscle memory carries over
--
-- Lua forces one departure from Nix: nothing is lazy, so a condition or a
-- template that depends on *other* options must be a function. It receives the
-- fully resolved config when the option is resolved:
--
--   files."/etc/sway/config".text = function(cfg) return render(cfg) end
--   archLua.packages = lib.mkIf(function(cfg) return cfg.services.sway.enable end) { "sway" }

local U = require("lib.util")
local Json = require("lib.json")
local Types = require("lib.types")

local M = {}

--- Environment for a template loaded with lib.load(). Same vocabulary as a
-- module (lib, types), minus `config`: reading an option while a file is
-- loading is the same mistake as inside a module, with the same fix --
-- wrap it in function(cfg).
function M.templateEnv(lib)
  local denied = setmetatable({}, {
    __index = function(_, k)
      error(string.format(
        "arch-lua: cannot read `config.%s` while a template is loading.\n"
        .. "  Return function(cfg) ... end instead; it is called with the resolved config.",
        tostring(k)), 2)
    end,
    __newindex = function(_, k) error("arch-lua: templates cannot assign config", 2) end,
  })
  return setmetatable({ lib = lib, types = Types, config = denied }, { __index = _G })
end

-- Reserved key marking a wrapper table. Option values must not use it.
M.WRAPPER = "__archlua"

M.priorities = {
  force = 50,
  normal = 100,
  default = 1000,
  before = 500,
  after = 1500,
}

--- Build the lib table bound to a repo root (for readable def origins).
function M.new(root)
  local lib = {}
  for k, v in pairs(M) do lib[k] = v end
  lib.root = root

  -- Report the caller of the wrapper, i.e. the user's module file:line.
  local function callSite()
    local info = debug.getinfo(3, "Sl")
    if not info then return "?" end
    local p = U.sourcePath(info.source)
    if not p then return "?" end
    return U.relativeTo(root, p) .. ":" .. tostring(info.currentline)
  end

  local function wrapper(kind, fields)
    local w = { [M.WRAPPER] = kind, origin = callSite() }
    for k, v in pairs(fields) do w[k] = v end
    return w
  end

  function lib.mkIf(cond, value)
    return wrapper("mkIf", { cond = cond, value = value })
  end

  function lib.mkDefault(value)
    return wrapper("override", { priority = lib.priorities.default, value = value })
  end

  function lib.mkForce(value)
    return wrapper("override", { priority = lib.priorities.force, value = value })
  end

  function lib.mkOverride(priority, value)
    if type(priority) ~= "number" then
      error("lib.mkOverride: priority must be a number", 2)
    end
    return wrapper("override", { priority = priority, value = value })
  end

  function lib.mkOrder(order, value)
    if type(order) ~= "number" then
      error("lib.mkOrder: order must be a number", 2)
    end
    return wrapper("order", { order = order, value = value })
  end

  function lib.mkBefore(value) return lib.mkOrder(lib.priorities.before, value) end
  function lib.mkAfter(value) return lib.mkOrder(lib.priorities.after, value) end

  function lib.mkMerge(values)
    if not U.isArray(values) then
      error("lib.mkMerge: expected a list of definitions", 2)
    end
    return wrapper("mkMerge", { values = values })
  end

  -- Pure helpers -------------------------------------------------------

  function lib.optional(cond, value)
    if cond then return { value } end
    return {}
  end

  function lib.optionals(cond, values)
    if cond then return values end
    return {}
  end

  function lib.mapAttrs(f, t)
    local out = {}
    for k, v in pairs(t) do out[k] = f(k, v) end
    return out
  end

  function lib.filterAttrs(f, t)
    local out = {}
    for k, v in pairs(t) do
      if f(k, v) then out[k] = v end
    end
    return out
  end

  function lib.genAttrs(names, f)
    local out = {}
    for _, n in ipairs(names) do out[n] = f(n) end
    return out
  end

  function lib.attrNames(t) return U.sortedKeys(t) end
  function lib.attrValues(t)
    local out = {}
    for _, k in ipairs(U.sortedKeys(t)) do out[#out + 1] = t[k] end
    return out
  end
  function lib.hasAttr(k, t) return t[k] ~= nil end
  function lib.getAttr(k, t)
    if t[k] == nil then error("lib.getAttr: attribute '" .. tostring(k) .. "' missing", 2) end
    return t[k]
  end

  function lib.concatStrings(list) return table.concat(list) end
  function lib.concatStringsSep(sep, list) return table.concat(list, sep) end

  function lib.concatMapStringsSep(sep, f, list)
    local out = {}
    for i, v in ipairs(list) do out[i] = f(v) end
    return table.concat(out, sep)
  end

  function lib.mapStringsSep(sep, f, list)
    local out = {}
    for i, v in ipairs(list) do out[i] = f(v) end
    return table.concat(out, sep)
  end

  function lib.mergeAttrs(a, b) return U.deepMerge(a, b) end
  function lib.recursiveUpdate(a, b) return U.deepMerge(a, b) end

  function lib.splitString(sep, s)
    local out, start = {}, 1
    while true do
      local i, j = s:find(sep, start, true)
      if not i then
        out[#out + 1] = s:sub(start)
        return out
      end
      out[#out + 1] = s:sub(start, i - 1)
      start = j + 1
    end
  end

  function lib.trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
  function lib.trimEnd(s) return (s:gsub("%s+$", "")) end
  function lib.hasPrefix(p, s) return s:sub(1, #p) == p end
  function lib.hasSuffix(p, s) return p == "" or s:sub(-#p) == p end
  function lib.removePrefix(p, s)
    if lib.hasPrefix(p, s) then return s:sub(#p + 1) end
    return s
  end

  function lib.escapeShellArg(s)
    if s:match("^[%w%-%._/+=:,@%%]+$") then return s end
    return "'" .. s:gsub("'", "'\\''") .. "'"
  end

  function lib.toUpper(s) return s:upper() end
  function lib.toLower(s) return s:lower() end

  function lib.unique(list)
    local seen, out = {}, {}
    for _, v in ipairs(list) do
      if not seen[v] then
        seen[v] = true
        out[#out + 1] = v
      end
    end
    return out
  end

  function lib.sort(list) return U.sortStrings(list) end
  function lib.length(list) return #list end
  function lib.head(list)
    if #list == 0 then error("lib.head: empty list", 2) end
    return list[1]
  end

  function lib.elem(x, list)
    for _, v in ipairs(list) do
      if v == x then return true end
    end
    return false
  end

  function lib.flatten(list)
    local out = {}
    local function go(t)
      for _, v in ipairs(t) do
        if U.isArray(v) then go(v) else out[#out + 1] = v end
      end
    end
    go(list)
    return out
  end

  function lib.range(a, b)
    local out = {}
    for i = a, b do out[#out + 1] = i end
    return out
  end

  function lib.nameValuePair(name, value) return { name = name, value = value } end

  function lib.toJSON(v) return Json.encode(v, { indent = 2 }) end

  --- Strip the common leading indentation of a [[ ]] block, the way Nix's
  -- '' strings do. Leading/trailing blank lines are dropped as well.
  function lib.dedent(s)
    local lines = {}
    for line in (s .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = line end
    while #lines > 0 and lines[1]:match("^%s*$") do table.remove(lines, 1) end
    while #lines > 0 and lines[#lines]:match("^%s*$") do lines[#lines] = nil end
    local indent
    for _, line in ipairs(lines) do
      if not line:match("^%s*$") then
        local n = #(line:match("^[ \t]*") or "")
        if indent == nil or n < indent then indent = n end
      end
    end
    if indent and indent > 0 then
      for i, line in ipairs(lines) do lines[i] = line:sub(indent + 1) end
    end
    return table.concat(lines, "\n")
  end

  --- Load another Lua file (a template, a helper) relative to the calling
  -- module's own directory. Returns whatever the file returns.
  function lib.load(relPath)
    if type(relPath) ~= "string" then
      error("lib.load: expected a path string", 2)
    end
    local info = debug.getinfo(2, "S")
    local callerPath = U.sourcePath(info and info.source)
    if not callerPath then
      error("lib.load: cannot determine the calling module's path", 2)
    end
    local base = callerPath:match("^(.*)/[^/]*$") or "."
    local target = relPath:sub(1, 1) == "/" and relPath or (base .. "/" .. relPath)
    -- Templates get the same vocabulary as modules: lib and types, but no
    -- `config` -- reading an option while loading a file is the same mistake
    -- it is inside a module, and it has the same fix: use function(cfg).
    local chunk, err = loadfile(target, "t", M.templateEnv(lib))
    if not chunk then
      error("lib.load: cannot load " .. target .. ": " .. tostring(err), 2)
    end
    return chunk()
  end

  lib.types = require("lib.types")
  lib.util = U

  return lib
end

return M
