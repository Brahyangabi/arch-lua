-- lib/modules.lua -- load `flake-or-init.lua`, resolve the host, follow imports.
--
-- A module file is a Lua chunk returning a table with (all optional):
--   imports     list of module paths
--   options     option declarations
--   config      the actual settings
--   assertions  list of { assertion = bool|fn|path, message = str }
--   warnings    same shape as assertions
--
-- Import paths resolve relative to the importing file first, then to the repo
-- root, with or without a `.lua` suffix.

local U = require("lib.util")
local Lib = require("lib.lib")
local Types = require("lib.types")

local M = {}

local MODULE_KEYS = {
  imports = true, options = true, config = true,
  assertions = true, warnings = true, description = true,
}

local function dirname(p)
  return p:match("^(.*)/[^/]*$") or "."
end

local function readConfigDenied(key)
  local msg = table.concat({
    "arch-lua: cannot read `config." .. tostring(key) .. "` while a module is loading.",
    "  Option values do not exist yet at that point. Wrap the expression in a function",
    "  and it will be called with the fully resolved config:",
    "      text = function(cfg) return ... cfg." .. tostring(key) .. " ... end",
    "      archLua.packages = lib.mkIf(function(cfg) return cfg." .. tostring(key) .. " end) { ... }",
    "      assertions = { { assertion = function(cfg) return cfg." .. tostring(key) .. " end, message = '...' } }",
  }, "\n")
  return msg
end

local function newEnv(lib, hostName)
  local denied = setmetatable({}, {
    __index = function(_, k) error(readConfigDenied(k), 2) end,
    __newindex = function(_, k) error(readConfigDenied(k), 2) end,
  })
  return setmetatable({
    lib = lib,
    types = Types,
    config = denied,
    host = hostName,
  }, { __index = _G })
end

local function loadChunk(abs, env, what)
  local chunk, err = loadfile(abs, "t", env)
  if not chunk then
    error("arch-lua: cannot load " .. what .. ": " .. tostring(err), 0)
  end
  local ok, result = pcall(chunk)
  if not ok then
    error("arch-lua: error in " .. what .. ":\n" .. tostring(result), 0)
  end
  return result
end

local function validateModule(res, rel)
  if type(res) ~= "table" then
    error(string.format("arch-lua: %s must return a table, got %s", rel, type(res)), 0)
  end
  for k in pairs(res) do
    if not MODULE_KEYS[k] then
      error(string.format(
        "arch-lua: %s has unknown top-level key '%s'\n" ..
        "  modules may return: imports, options, config, assertions, warnings, description",
        rel, tostring(k)), 0)
    end
  end
  if res.imports ~= nil then
    if not U.isArray(res.imports) then
      error(string.format("arch-lua: %s: `imports` must be a list of module paths", rel), 0)
    end
    for _, spec in ipairs(res.imports) do
      if type(spec) ~= "string" then
        error(string.format("arch-lua: %s: import entries must be strings, got %s", rel, type(spec)), 0)
      end
    end
  end
  for _, field in ipairs({ "assertions", "warnings" }) do
    local list = res[field]
    if list ~= nil then
      if not U.isArray(list) then
        error(string.format("arch-lua: %s: `%s` must be a list", rel, field), 0)
      end
      for i, entry in ipairs(list) do
        if type(entry) ~= "table" or entry.assertion == nil then
          error(string.format(
            "arch-lua: %s: %s[%d] must be { assertion = ..., message = ... }", rel, field, i), 0)
        end
        if entry.message ~= nil and type(entry.message) ~= "string" then
          error(string.format("arch-lua: %s: %s[%d].message must be a string", rel, field, i), 0)
        end
      end
    end
  end
  return res
end

--- `input:NAME/relative/path` -- a module that lives in a fetched input.
-- Returns absPath, nil or nil, err.
local function resolveInputImport(inputs, spec)
  local rest = spec:sub(7)
  if rest == "" then
    return nil, "import '" .. spec .. "': expected `input:NAME/path.lua`"
  end
  local name, rel = rest:match("^([^/]+)/?(.*)$")
  if not name then
    return nil, "import '" .. spec .. "': expected `input:NAME/path.lua`"
  end
  if not inputs then
    return nil, "import '" .. spec .. "': inputs are not available here\n"
      .. "  (imports from inputs work in `plan`, `apply`, `eval`, `check` and `flake`)"
  end
  local dir, err = inputs:tree(name)
  if not dir then return nil, "import '" .. spec .. "': " .. tostring(err) end
  if rel == "" or rel == "." then return dir end
  return dir .. "/" .. rel
end

local function resolveImport(root, fromAbs, spec)
  local candidates = {}
  local function push(p)
    candidates[#candidates + 1] = p
    if not p:match("%.lua$") then candidates[#candidates + 1] = p .. ".lua" end
  end
  if spec:sub(1, 1) == "/" then
    push(spec)
  else
    push(dirname(fromAbs) .. "/" .. spec)
    push(root .. "/" .. spec)
  end
  for _, cand in ipairs(candidates) do
    local f = io.open(cand, "r")
    if f then
      f:close()
      -- normalise `a/b/../c` cheaply so the same file is not loaded twice
      local parts = {}
      for seg in cand:gmatch("[^/]+") do
        if seg == ".." then
          if #parts > 0 then parts[#parts] = nil end
        elseif seg ~= "." then
          parts[#parts + 1] = seg
        end
      end
      -- keep the shape of the candidate: a relative root must not become a
      -- path under the filesystem root
      local joined = table.concat(parts, "/")
      if cand:sub(1, 1) == "/" then return "/" .. joined end
      return joined
    end
  end
  return nil, candidates
end

--- Load the entry file and return { hosts, default, inputs }.
function M.loadEntry(root, entryName)
  local abs = root .. "/" .. entryName
  local env = newEnv(Lib.new(root), nil)
  local res = loadChunk(abs, env, entryName)
  if type(res) ~= "table" then
    error("arch-lua: " .. entryName .. " must return a table with `hosts`", 0)
  end
  if type(res.hosts) ~= "table" or next(res.hosts) == nil then
    error("arch-lua: " .. entryName .. " must define at least one host in `hosts`", 0)
  end
  for name, spec in pairs(res.hosts) do
    if type(spec) ~= "string" then
      error(string.format("arch-lua: host '%s' must map to a module path string", tostring(name)), 0)
    end
  end
  return res
end

--- Load `host` and every module it imports, in evaluation order
-- (imports first, then the importing module; duplicates appear once).
function M.load(root, entryName, hostName, opts)
  opts = opts or {}
  local inputs = opts.inputs
  local entry = M.loadEntry(root, entryName)
  local hostSpec = entry.hosts[hostName]
  if not hostSpec then
    local names = U.sortedKeys(entry.hosts)
    error(string.format(
      "arch-lua: unknown host '%s' (known hosts: %s)\n  defined in %s",
      tostring(hostName), table.concat(names, ", "), entryName), 0)
  end

  local lib = Lib.new(root)
  local env = newEnv(lib, hostName)
  local modules, visited, stack = {}, {}, {}

  --- A module inside an input is named by where it came from, not by a path
  -- that walks out of the repo.
  local function displayName(abs)
    if inputs then
      local name, rest = inputs:nameFor(abs)
      if name then return "input:" .. name .. "/" .. rest end
    end
    return U.relativeTo(root, abs)
  end

  local function load(abs)
    if visited[abs] then return end
    for i = 1, #stack do
      if stack[i] == abs then
        local chain = {}
        for j = i, #stack do chain[#chain + 1] = displayName(stack[j]) end
        chain[#chain + 1] = displayName(abs)
        error("arch-lua: import cycle:\n  " .. table.concat(chain, "\n  -> "), 0)
      end
    end
    stack[#stack + 1] = abs
    local rel = displayName(abs)
    local res = validateModule(loadChunk(abs, env, rel), rel)
    for _, spec in ipairs(res.imports or {}) do
      local childAbs, tried
      if spec:sub(1, 6) == "input:" then
        local err
        childAbs, err = resolveInputImport(inputs, spec)
        if not childAbs then
          error("arch-lua: " .. rel .. ": " .. tostring(err), 0)
        end
      else
        childAbs, tried = resolveImport(root, abs, spec)
      end
      if not childAbs then
        error(string.format(
          "arch-lua: %s: cannot resolve import '%s'\n  tried:\n    %s",
          rel, spec, table.concat(tried, "\n    ")), 0)
      end
      load(childAbs)
    end
    stack[#stack] = nil
    visited[abs] = true
    modules[#modules + 1] = {
      path = abs,
      rel = rel,
      options = res.options,
      config = res.config,
      assertions = res.assertions,
      warnings = res.warnings,
    }
  end

  local hostAbs, tried = resolveImport(root, root .. "/" .. entryName, hostSpec)
  if not hostAbs then
    error(string.format(
      "arch-lua: host '%s' points at '%s', which does not exist\n  tried:\n    %s",
      hostName, hostSpec, table.concat(tried, "\n    ")), 0)
  end
  load(hostAbs)

  return { host = hostName, hostPath = hostAbs, entry = entry, modules = modules, lib = lib }
end

return M
