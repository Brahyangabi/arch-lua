-- lib/types.lua -- option types: validation plus optional merge semantics.
--
-- A type is a plain table:
--   name      human readable, used in error messages ("a list of package")
--   check(v)  -> nil on success, or an error string
--   merge(a,b,ctx) optional; its presence is what makes a type mergeable
--
-- Mergeable types (lists, lines, attrsets) fold every definition together.
-- Non-mergeable types (bool, str, int, enum, ...) resolve by priority and
-- report a conflict if two definitions tie.
--
-- ctx = { path = "services.sway.gaps", fail = function(fmt, ...) end }

local U = require("lib.util")
local Json = require("lib.json")

local M = {}

local function typeName(v)
  local t = type(v)
  if t == "table" then
    if U.isArray(v) then return "a list" end
    return "an attribute set"
  end
  if t == "nil" then return "null" end
  return "a " .. t
end

local function mk(spec)
  assert(spec.name, "type needs a name")
  spec.mergeable = spec.merge ~= nil
  return spec
end

M.bool = mk{
  name = "bool",
  check = function(v)
    if type(v) ~= "boolean" then return "expected bool, got " .. typeName(v) end
  end,
}

M.int = mk{
  name = "int",
  check = function(v)
    if type(v) ~= "number" or v % 1 ~= 0 then
      return "expected int, got " .. typeName(v)
    end
  end,
}

M.float = mk{
  name = "float",
  check = function(v)
    if type(v) ~= "number" then return "expected float, got " .. typeName(v) end
  end,
}

M.port = mk{
  name = "port",
  check = function(v)
    if type(v) ~= "number" or v % 1 ~= 0 or v < 0 or v > 65535 then
      return "expected a port (0-65535), got " .. typeName(v)
    end
  end,
}

M.str = mk{
  name = "str",
  check = function(v)
    if type(v) ~= "string" then return "expected str, got " .. typeName(v) end
  end,
}

M.path = mk{
  name = "path",
  check = function(v)
    if type(v) ~= "string" then return "expected path, got " .. typeName(v) end
    if v == "" then return "expected a non-empty path" end
  end,
}

M.package = mk{
  name = "package",
  check = function(v)
    if type(v) ~= "string" then return "expected package name, got " .. typeName(v) end
    if v == "" then return "expected a non-empty package name" end
    if v:find("%s") then return "package names cannot contain whitespace: " .. v end
  end,
}

M.lines = mk{
  name = "lines",
  check = function(v)
    if type(v) ~= "string" then return "expected text, got " .. typeName(v) end
  end,
  merge = function(a, b)
    a, b = U.chomp(a), U.chomp(b)
    if a == "" then return b end
    if b == "" then return a end
    return a .. "\n" .. b
  end,
}

M.attrs = mk{
  name = "attrs",
  check = function(v)
    if type(v) ~= "table" then return "expected an attribute set, got " .. typeName(v) end
    -- `{}` is ambiguous in Lua; accept it as an (empty) attribute set
    if U.isNonEmptyArray(v) then return "expected an attribute set, got a list" end
  end,
  merge = function(a, b) return U.deepMerge(a, b) end,
}

M.anything = mk{
  name = "anything",
  check = function() end,
}

function M.enum(values, name)
  local allowed = {}
  for i, v in ipairs(values) do allowed[v] = true end
  local sorted = {}
  for i, v in ipairs(values) do sorted[i] = tostring(v) end
  return mk{
    name = name or "enum",
    check = function(v)
      if not allowed[v] then
        return string.format("expected one of {%s}, got %s",
          table.concat(sorted, ", "), typeName(v) == "a string" and ("'" .. tostring(v) .. "'") or typeName(v))
      end
    end,
  }
end

function M.listOf(elem)
  return mk{
    name = "list of " .. elem.name,
    check = function(v)
      local isArray = U.isArray(v)
      if not isArray then return "expected a list of " .. elem.name .. ", got " .. typeName(v) end
      for i = 1, #v do
        local err = elem.check(v[i])
        if err then return string.format("list element %d: %s", i, err) end
      end
    end,
    merge = function(a, b)
      local out = {}
      for i = 1, #a do out[#out + 1] = a[i] end
      for i = 1, #b do out[#out + 1] = b[i] end
      return out
    end,
  }
end

function M.attrsOf(elem)
  return mk{
    name = "attribute set of " .. elem.name,
    check = function(v)
      if type(v) ~= "table" then return "expected an attribute set, got " .. typeName(v) end
      if U.isNonEmptyArray(v) then return "expected an attribute set, got a list" end
      for k, val in pairs(v) do
        local err = elem.check(val)
        if err then return string.format("attribute %q: %s", tostring(k), err) end
      end
    end,
    merge = function(a, b, ctx)
      local out = {}
      for k, v in pairs(a) do out[k] = v end
      for k, v in pairs(b) do
        if out[k] == nil then
          out[k] = v
        elseif elem.merge then
          out[k] = elem.merge(out[k], v, {
            path = ctx.path .. "." .. U.quoteKey(k),
            fail = ctx.fail,
          })
        elseif U.deepEqual(out[k], v) then
          -- identical definitions from two modules are not a conflict
        else
          ctx.fail("attribute %q conflicts and type %s does not merge",
            tostring(k), elem.name)
        end
      end
      return out
    end,
  }
end

function M.nullOr(elem)
  return mk{
    name = "null or " .. elem.name,
    check = function(v)
      if v == nil or v == Json.null then return nil end
      return elem.check(v)
    end,
    merge = elem.merge and function(a, b, ctx)
      if a == Json.null then return b end
      if b == Json.null then return a end
      return elem.merge(a, b, ctx)
    end or nil,
  }
end

function M.oneOf(types)
  local names = {}
  for i, t in ipairs(types) do names[i] = t.name end
  return mk{
    name = "one of {" .. table.concat(names, ", ") .. "}",
    check = function(v)
      local errs = {}
      for _, t in ipairs(types) do
        local err = t.check(v)
        if not err then return nil end
        errs[#errs + 1] = err
      end
      return "value matches none of the allowed types: " .. table.concat(errs, "; ")
    end,
    merge = function(a, b, ctx)
      for _, t in ipairs(types) do
        if t.merge and not t.check(a) and not t.check(b) then
          return t.merge(a, b, ctx)
        end
      end
      ctx.fail("cannot merge values of type %s", names[1])
    end,
  }
end

--- True if `t` looks like a type table (used to accept `options.foo = types.str`).
function M.isType(t)
  return type(t) == "table" and type(t.name) == "string" and type(t.check) == "function"
end

return M
