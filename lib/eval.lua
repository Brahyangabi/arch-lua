-- lib/eval.lua -- evaluate a host: modules -> option tree -> definitions -> config.
--
-- Pipeline:
--   1. load flake-or-init.lua, pick the host, follow imports   (lib/modules.lua)
--   2. collect every option declaration into one tree          (lib/options.lua)
--   3. flatten every module's `config` into per-option defs, carrying
--      condition/priority/order/origin metadata through mkIf & friends
--   4. resolve option values on demand, with cycle detection and caching
--   5. materialise the whole config, then run assertions/warnings
--
-- Nothing here touches the system: evaluation is a pure function of the repo.

local U = require("lib.util")
local Options = require("lib.options")
local Merge = require("lib.merge")
local Modules = require("lib.modules")
local Lib = require("lib.lib")
local Json = require("lib.json")

local M = {}

local NORMAL_PRIORITY = Lib.priorities.normal
local NORMAL_ORDER = 1000

-- Definition flattening --------------------------------------------------

local function unknownOptionError(reg, path, origin)
  local key = U.pathString(path)
  local parentPath, name = {}, path[#path]
  for i = 1, #path - 1 do parentPath[i] = path[i] end
  local parent = #parentPath > 0 and reg.byPath[U.pathString(parentPath)] or nil
  local hint = ""
  if parent and next(parent.children) then
    local names = U.sortedKeys(parent.children)
    hint = "\n  options under '" .. U.pathString(parentPath) .. "': " ..
      table.concat(names, ", ")
  elseif #parentPath == 0 then
    local names = U.sortedKeys(reg.root.children)
    hint = "\n  known top-level options: " .. table.concat(names, ", ")
  end
  error(string.format(
    "arch-lua: option '%s' does not exist (defined in %s)%s",
    key, tostring(origin), hint), 0)
end

local flattenNode

local function flattenChildren(ctx, node, path, meta)
  for k, v in pairs(node) do
    local childPath = {}
    for i = 1, #path do childPath[i] = path[i] end
    childPath[#childPath + 1] = k
    flattenNode(ctx, v, childPath, meta)
  end
end

flattenNode = function(ctx, node, path, meta)
  local wrapper = type(node) == "table" and node[Lib.WRAPPER] or nil

  if wrapper then
    local origin = node.origin or meta.origin
    local inherited = {
      conds = meta.conds, priority = meta.priority, order = meta.order, origin = origin,
    }
    if wrapper == "mkIf" then
      if node.cond == nil then
        error("arch-lua: lib.mkIf at " .. tostring(origin) .. ": condition is nil", 0)
      end
      local conds = {}
      for i = 1, #meta.conds do conds[i] = meta.conds[i] end
      conds[#conds + 1] = { cond = node.cond, origin = origin }
      local child = {
        conds = conds, priority = meta.priority, order = meta.order, origin = origin,
      }
      return flattenNode(ctx, node.value, path, child)
    elseif wrapper == "override" then
      return flattenNode(ctx, node.value, path, {
        conds = meta.conds, priority = node.priority, order = meta.order, origin = origin,
      })
    elseif wrapper == "order" then
      return flattenNode(ctx, node.value, path, {
        conds = meta.conds, priority = meta.priority, order = node.order, origin = origin,
      })
    elseif wrapper == "mkMerge" then
      for _, v in ipairs(node.values) do
        flattenNode(ctx, v, path, inherited)
      end
      return
    else
      error("arch-lua: unknown definition wrapper '" .. tostring(wrapper) .. "' at " .. tostring(origin), 0)
    end
  end

  local optNode = Options.get(ctx.reg, path)
  if not optNode then
    unknownOptionError(ctx.reg, path, meta.origin)
  end

  if Options.isLeaf(optNode) then
    ctx.seq = ctx.seq + 1
    local list = ctx.defs[optNode.key]
    if not list then
      list = {}
      ctx.defs[optNode.key] = list
    end
    list[#list + 1] = {
      key = optNode.key,
      path = path,
      value = node,
      prio = meta.priority,
      order = meta.order,
      conds = meta.conds,
      origin = meta.origin,
      seq = ctx.seq,
    }
    return
  end

  -- a group of options
  if type(node) ~= "table" or U.isNonEmptyArray(node) then
    error(string.format(
      "arch-lua: option '%s' is a group of options, it cannot be assigned a value (defined in %s)",
      optNode.key, tostring(meta.origin)), 0)
  end
  flattenChildren(ctx, node, path, meta)
end

local function collectDefs(reg, modules)
  local ctx = { reg = reg, defs = {}, seq = 0 }
  for _, mod in ipairs(modules) do
    local cfg = mod.config
    if cfg ~= nil then
      if type(cfg) ~= "table" then
        error("arch-lua: " .. mod.rel .. ": `config` must be a table", 0)
      end
      local meta = {
        conds = {}, priority = NORMAL_PRIORITY, order = NORMAL_ORDER, origin = mod.rel,
      }
      flattenChildren(ctx, cfg, {}, meta)
    end
  end
  return ctx.defs
end

-- Resolver ---------------------------------------------------------------

local Resolver = {}
Resolver.__index = Resolver

function Resolver.new(reg, defs)
  return setmetatable({
    reg = reg, defs = defs,
    cache = {}, stack = {}, idx = {}, prov = {},
  }, Resolver)
end

--- Proxy exposing the resolved config: cfg.services.sway.enable, cfg.files["/etc/x"], ...
function Resolver:proxy(path)
  local resolver = self
  return setmetatable({}, {
    __index = function(_, k)
      local childPath = {}
      for i = 1, #path do childPath[i] = path[i] end
      childPath[#childPath + 1] = k
      return resolver:access(childPath)
    end,
    __tostring = function()
      return "<config " .. U.pathString(path) .. ">"
    end,
    __metatable = "config",
  })
end

function Resolver:access(path)
  local key = U.pathString(path)
  local node = self.reg.byPath[key]
  if not node then
    error(string.format(
      "arch-lua: tried to read 'config.%s', which is not a declared option", key), 0)
  end
  if next(node.children) then return self:proxy(path) end
  return self:resolve(key)
end

--- Evaluate a condition: bool, function(cfg), or an option path string.
function Resolver:condHolds(cond, origin)
  local kind = type(cond)
  local value
  if kind == "boolean" then
    return cond
  elseif kind == "function" then
    value = cond(self:proxy({}))
  elseif kind == "string" then
    value = self:access(U.splitPath(cond))
  elseif kind == "table" and cond.cond ~= nil then
    return self:condHolds(cond.cond, cond.origin or origin)
  else
    error(string.format(
      "arch-lua: condition at %s must be a bool, a function(cfg) or an option path string, got %s",
      tostring(origin), kind), 0)
  end
  if type(value) ~= "boolean" then
    error(string.format(
      "arch-lua: condition at %s evaluated to %s instead of a bool",
      tostring(origin), type(value)), 0)
  end
  return value
end

local function defsHold(resolver, def)
  for _, c in ipairs(def.conds) do
    if not resolver:condHolds(c.cond, c.origin or def.origin) then return false end
  end
  return true
end

--- Sentinel for a definition that a conditional removed.
local DROPPED = setmetatable({}, { __tostring = function() return "<dropped>" end })
M.DROPPED = DROPPED

--- Resolve lazily-evaluated values inside a definition.
--
-- Two mechanisms, both depth-first:
--   * any function is a thunk, called with the resolved config
--   * any wrapper table (mkIf and friends) that survived the flattener because
--     it sat *inside* a value rather than on an option path -- e.g.
--     `files = { ["/etc/x"] = lib.mkIf cond { text = ... } }` -- is evaluated
--     here, and removed from the result when its condition is false.
--
-- Priority wrappers found here only contribute their value: merging for the
-- enclosing option has already happened, so a priority has nothing to arbitrate.
function Resolver:force(v, depth)
  depth = depth or 0
  if depth > 64 then
    error("arch-lua: thunk expansion exceeded 64 levels (a function returning itself?)", 0)
  end
  if v == Json.null or v == DROPPED then return v end

  local tv = type(v)
  if tv == "function" then
    return self:force(v(self:proxy({})), depth + 1)
  end
  if tv ~= "table" then return v end

  local kind = rawget(v, Lib.WRAPPER)
  if kind == "mkIf" then
    if self:condHolds(rawget(v, "cond"), rawget(v, "origin")) then
      return self:force(rawget(v, "value"), depth + 1)
    end
    return DROPPED
  elseif kind == "override" or kind == "order" then
    return self:force(rawget(v, "value"), depth + 1)
  elseif kind == "mkMerge" then
    local acc
    for _, sub in ipairs(rawget(v, "values")) do
      local forced = self:force(sub, depth + 1)
      if forced ~= DROPPED then
        if acc == nil then
          acc = forced
        elseif type(acc) == "table" and type(forced) == "table" then
          if U.isArray(acc) and U.isArray(forced) then
            for i = 1, #forced do acc[#acc + 1] = forced[i] end
          else
            acc = U.deepMerge(acc, forced)
          end
        else
          error("arch-lua: lib.mkMerge inside a value cannot combine " ..
            type(acc) .. " with " .. type(forced), 0)
        end
      end
    end
    return acc or DROPPED
  end

  local out = {}
  if U.isArray(v) then
    for i = 1, #v do
      local forced = self:force(v[i], depth + 1)
      if forced ~= DROPPED then out[#out + 1] = forced end
    end
  else
    for k, val in pairs(v) do
      local forced = self:force(val, depth + 1)
      if forced ~= DROPPED then out[k] = forced end
    end
  end
  return out
end

local function originsHint(defs)
  if #defs == 0 then return "" end
  local lines = { "\n  defined at:" }
  for _, d in ipairs(defs) do
    lines[#lines + 1] = "    " .. tostring(d.origin)
  end
  return table.concat(lines, "\n")
end

function Resolver:resolve(key)
  local cached = self.cache[key]
  if cached ~= nil then return cached end

  if self.idx[key] then
    local chain = {}
    for i = self.idx[key], #self.stack do chain[#chain + 1] = self.stack[i] end
    chain[#chain + 1] = key
    error("arch-lua: infinite recursion while evaluating config:\n  " ..
      table.concat(chain, "\n  -> ") ..
      "\n  hint: an option is defined in terms of its own value", 0)
  end

  self.stack[#self.stack + 1] = key
  self.idx[key] = #self.stack

  local node = self.reg.byPath[key]
  local all = self.defs[key] or {}
  local active = {}
  for _, d in ipairs(all) do
    if defsHold(self, d) then
      d.value = self:force(d.value)
      active[#active + 1] = d
    end
  end

  local value, used
  local usedDefault = false
  if #active == 0 then
    if not node.hasDefault then
      error(string.format("arch-lua: option '%s' is used but never defined%s",
        key, originsHint(all)), 0)
    end
    value = self:force(node.default)
    usedDefault = true
    used = {}
  else
    value, used = Merge.apply(node, active)
    value = self:force(value)
    used = used or active
  end

  self.stack[#self.stack] = nil
  self.idx[key] = nil
  self.cache[key] = value
  self.prov[key] = {
    active = used, all = all, conditioned = active, usedDefault = usedDefault, value = value,
  }
  return value
end

--- Materialise every declared option into a plain Lua table.
function Resolver:resolveAll()
  local function go(node)
    local out = {}
    for _, k in ipairs(U.sortedKeys(node.children)) do
      local child = node.children[k]
      if next(child.children) then
        out[k] = go(child)
      else
        out[k] = self:resolve(child.key)
      end
    end
    return out
  end
  return go(self.reg.root)
end

-- Public entry point -----------------------------------------------------

--- Evaluate a host.
-- opts = { root, entry = "flake-or-init.lua", host }
function M.evaluate(opts)
  if not opts or not opts.root then
    error("arch-lua: evaluate() needs opts.root", 2)
  end
  local entryName = opts.entry or "flake-or-init.lua"
  local loaded = Modules.load(opts.root, entryName, opts.host, { inputs = opts.inputs })
  local lib = Lib.new(opts.root)
  loaded.lib = lib

  local reg = Options.new()
  for _, mod in ipairs(loaded.modules) do
    if mod.options ~= nil then
      if type(mod.options) ~= "table" then
        error("arch-lua: " .. mod.rel .. ": `options` must be a table", 0)
      end
      Options.addModule(reg, mod.options, mod.rel)
    end
  end

  local defs = collectDefs(reg, loaded.modules)
  local resolver = Resolver.new(reg, defs)
  local config = resolver:resolveAll()

  -- assertions and warnings
  local failed, warnings = {}, {}
  for _, mod in ipairs(loaded.modules) do
    for _, a in ipairs(mod.assertions or {}) do
      if not resolver:condHolds(a.assertion, mod.rel .. " (assertion)") then
        failed[#failed + 1] = {
          message = a.message or ("assertion failed in " .. mod.rel),
          origin = mod.rel,
        }
      end
    end
    for _, w in ipairs(mod.warnings or {}) do
      if not resolver:condHolds(w.assertion, mod.rel .. " (warning)") then
        warnings[#warnings + 1] = {
          message = w.message or ("warning in " .. mod.rel),
          origin = mod.rel,
        }
      end
    end
  end

  return {
    host = loaded.host,
    hostPath = U.relativeTo(opts.root, loaded.hostPath),
    modules = loaded.modules,
    entry = loaded.entry,
    optionCount = #Options.leaves(reg),
    config = config,
    provenance = resolver.prov,
    assertions = failed,
    warnings = warnings,
    resolver = resolver,
    registry = reg,
  }
end

return M
