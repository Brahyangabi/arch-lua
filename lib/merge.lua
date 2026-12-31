-- lib/merge.lua -- turn a list of definitions for one option into a value.
--
-- Priority filtering happens first, then merging, exactly like NixOS:
--
--   1. among all definitions that survived their mkIf conditions, keep only
--      those with the lowest priority number (mkForce 50 < normal 100 <
--      mkDefault 1000). So `lib.mkForce` beats a merged list, and a plain
--      definition makes mkDefault-ed ones disappear.
--   2. if the type is mergeable (lists, lines, attrsets) fold the survivors
--      together, ordered by `order` (mkBefore 500 < normal 1000 < mkAfter 1500)
--      and then by definition order.
--   3. otherwise the survivors must all agree; a tie with different values is
--      reported with every origin.

local U = require("lib.util")
local Json = require("lib.json")

local M = {}

--- Short rendering of a value for error messages.
function M.repr(v)
  local ok, encoded = pcall(Json.encode, v)
  if ok then
    if #encoded > 60 then encoded = encoded:sub(1, 57) .. "..." end
    return encoded
  end
  return tostring(v)
end

local function defLine(d)
  return string.format("    %s (priority %d): %s",
    tostring(d.origin), d.prio, M.repr(d.value))
end

local function validate(node, defs)
  local t = node.type
  for _, d in ipairs(defs) do
    local err = t.check(d.value)
    if err then
      error(string.format(
        "arch-lua: option '%s' has an invalid definition\n  %s: %s\n  (type is %s)",
        node.key, tostring(d.origin), err, t.name), 0)
    end
  end
end

local function validateResult(node, value)
  local err = node.type.check(value)
  if err then
    error(string.format("arch-lua: option '%s': merged value is invalid: %s (type is %s)",
      node.key, err, node.type.name), 0)
  end
end

--- Apply definitions to an option. `defs` are already condition-filtered and
-- thunk-forced, and must be non-empty. Returns value, usedDefs.
function M.apply(node, defs)
  local t = node.type
  validate(node, defs)

  -- 1. priority filter: only the winning priority contributes
  local minPrio = defs[1].prio
  for i = 2, #defs do
    if defs[i].prio < minPrio then minPrio = defs[i].prio end
  end
  local used = {}
  for _, d in ipairs(defs) do
    if d.prio == minPrio then used[#used + 1] = d end
  end

  -- 2/3. merge or agree
  if t.mergeable then
    table.sort(used, function(a, b)
      if a.order ~= b.order then return a.order < b.order end
      return a.seq < b.seq
    end)
    local ctx = {
      path = node.key,
      fail = function(fmt, ...)
        error(string.format("arch-lua: option '%s': %s", node.key, string.format(fmt, ...)), 0)
      end,
    }
    local acc = used[1].value
    for i = 2, #used do
      acc = t.merge(acc, used[i].value, ctx)
    end
    validateResult(node, acc)
    return acc, used
  end

  local first = used[1]
  for i = 2, #used do
    if not U.deepEqual(first.value, used[i].value) then
      local lines = {}
      for _, d in ipairs(used) do lines[#lines + 1] = defLine(d) end
      error(string.format(
        "arch-lua: conflicting definitions for option '%s'\n%s\n" ..
        "  hint: settle it with lib.mkDefault (...) or lib.mkForce (...)",
        node.key, table.concat(lines, "\n")), 0)
    end
  end
  validateResult(node, first.value)
  return first.value, used
end

return M
