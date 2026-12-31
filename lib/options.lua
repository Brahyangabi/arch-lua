-- lib/options.lua -- the declared option tree.
--
-- Modules declare options; the tree is built once, before any config is
-- flattened, so that the flattener can tell "this path is a value" from
-- "this path is a group of options".
--
-- Declaration forms:
--   options.archLua.hostName = { type = types.str, description = "..." }
--   options.archLua.packages = types.listOf(types.package)   -- shorthand

local U = require("lib.util")
local Types = require("lib.types")

local M = {}

local DECL_KEYS = {
  type = true, default = true, description = true, example = true,
}

function M.new()
  return { root = { path = {}, key = "", children = {} }, byPath = {} }
end

local function setKey(path)
  return U.pathString(path)
end

local function childFor(reg, node, k)
  local child = node.children[k]
  if not child then
    local path = {}
    for i = 1, #node.path do path[i] = node.path[i] end
    path[#path + 1] = k
    child = { path = path, key = setKey(path), name = k, children = {} }
    node.children[k] = child
    -- groups are addressable too: the flattener needs to know that
    -- `users` exists before it can descend into `users.users`
    reg.byPath[child.key] = child
  end
  return child
end

local function isDeclTable(v)
  if type(v) ~= "table" then return false end
  if Types.isType(v) then return true end
  return Types.isType(v.type)
end

--- Register one option declaration at `path`.
local function registerLeaf(reg, node, path, decl, origin)
  local t, default, description
  if Types.isType(decl) then
    t = decl
  else
    for k in pairs(decl) do
      if not DECL_KEYS[k] then
        U.errorf(4, "%s: option '%s' has unknown declaration key '%s' (allowed: %s)",
          origin, setKey(path), tostring(k), "type, default, description, example")
      end
    end
    t = decl.type
    default = decl.default
    description = decl.description
  end

  if next(node.children) then
    U.errorf(4, "%s: option '%s' is declared both as a value and as a group of options",
      origin, setKey(path))
  end

  if node.type then
    if node.type.name ~= t.name then
      U.errorf(4, "%s: option '%s' is declared twice with different types: %s (already declared at %s) vs %s",
        origin, setKey(path), node.type.name, node.declOrigin, t.name)
    end
    -- identical re-declaration is allowed; keep the first default
    if default ~= nil and node.default == nil then
      node.default = default
      node.hasDefault = true
      node.defaultOrigin = origin
    end
    return node
  end

  node.type = t
  node.default = default
  node.hasDefault = default ~= nil
  node.description = description
  node.declOrigin = origin
  node.defaultOrigin = origin
  reg.byPath[node.key] = node
  return node
end

local function registerTree(reg, node, declTree, origin)
  for k, v in pairs(declTree) do
    if type(k) ~= "string" and type(k) ~= "number" then
      U.errorf(4, "%s: option names must be strings, got %s", origin, type(k))
    end
    local child = childFor(reg, node, k)
    if isDeclTable(v) then
      registerLeaf(reg, child, child.path, v, origin)
    elseif type(v) == "table" then
      if child.type then
        U.errorf(4, "%s: option '%s' is declared both as a value and as a group of options",
          origin, setKey(child.path))
      end
      registerTree(reg, child, v, origin)
    else
      U.errorf(4, "%s: option '%s' must be declared as { type = ... } or a type, got %s",
        origin, setKey(child.path), type(v))
    end
  end
end

--- Add a module's `options` table to the registry.
function M.addModule(reg, declTree, origin)
  registerTree(reg, reg.root, declTree, origin)
end

--- Look up a node by path array.
function M.get(reg, path)
  return reg.byPath[U.pathString(path)]
end

function M.isLeaf(node)
  return node ~= nil and node.type ~= nil and next(node.children) == nil
end

function M.isGroup(node)
  return node ~= nil and next(node.children) ~= nil
end

--- Iterate every declared leaf option, depth-first in declaration order.
function M.leaves(reg)
  local out = {}
  local function go(node)
    if M.isLeaf(node) then
      out[#out + 1] = node
    else
      for _, k in ipairs(U.sortedKeys(node.children)) do
        go(node.children[k])
      end
    end
  end
  go(reg.root)
  return out
end

return M
