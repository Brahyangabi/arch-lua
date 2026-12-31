-- lib/json.lua -- JSON encode/decode with deterministic output.
--
-- The manifest written to /var/lib/arch-lua must be byte-stable for the same
-- desired state, otherwise every apply looks like a change. So keys are always
-- emitted in sorted order and there is no timestamp in the encoder's control.

local U = require("lib.util")

local M = {}

--- Sentinel for JSON null (Lua nil cannot live in a table).
M.null = setmetatable({}, { __tostring = function() return "json.null" end })

--- Mark a table as a JSON array even when it is empty. An empty Lua table is
-- ambiguous, so the encoder treats it as `{}` unless it carries this marker.
function M.array(t)
  return setmetatable(t or {}, { __jsonarray = true })
end

local ESCAPES = {
  ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
  ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
}

local function escapeString(s)
  return (s:gsub('[%z\1-\31\\"]', function(c)
    return ESCAPES[c] or string.format("\\u%04x", c:byte())
  end))
end

local function isInteger(n)
  return type(n) == "number" and n % 1 == 0 and n >= -2 ^ 53 and n <= 2 ^ 53
end

local function encodeValue(v, out, indent, level)
  local tv = type(v)
  if v == nil or v == M.null then
    out[#out + 1] = "null"
  elseif tv == "boolean" then
    out[#out + 1] = v and "true" or "false"
  elseif tv == "number" then
    if isInteger(v) then
      out[#out + 1] = string.format("%d", v)
    elseif v ~= v or v == math.huge or v == -math.huge then
      U.errorf(3, "json: cannot encode non-finite number")
    else
      out[#out + 1] = string.format("%.17g", v)
    end
  elseif tv == "string" then
    out[#out + 1] = '"' .. escapeString(v) .. '"'
  elseif tv == "table" then
    local isArray, n
    if next(v) == nil then
      local mt = getmetatable(v)
      isArray = (mt ~= nil and mt.__jsonarray == true)
      n = 0
    else
      isArray, n = U.isArray(v)
    end
    local pad = indent and ("\n" .. string.rep(" ", (level + 1) * indent)) or ""
    local padEnd = indent and ("\n" .. string.rep(" ", level * indent)) or ""
    if isArray then
      if n == 0 then out[#out + 1] = "[]"; return end
      out[#out + 1] = "["
      for i = 1, n do
        if i > 1 then out[#out + 1] = "," end
        out[#out + 1] = pad
        encodeValue(v[i], out, indent, level + 1)
      end
      out[#out + 1] = padEnd .. "]"
    else
      local keys = U.sortedKeys(v)
      if #keys == 0 then out[#out + 1] = "{}"; return end
      out[#out + 1] = "{"
      local first = true
      for _, k in ipairs(keys) do
        if not first then out[#out + 1] = "," end
        first = false
        out[#out + 1] = pad .. '"' .. escapeString(tostring(k)) .. '":'
        if indent then out[#out + 1] = " " end
        encodeValue(v[k], out, indent, level + 1)
      end
      out[#out + 1] = padEnd .. "}"
    end
  elseif tv == "function" then
    U.errorf(3, "json: cannot encode a function (option values must be data)")
  else
    U.errorf(3, "json: cannot encode a %s", tv)
  end
end

--- Encode `v` as JSON. opts.indent = number of spaces (nil for compact).
function M.encode(v, opts)
  opts = opts or {}
  local out = {}
  encodeValue(v, out, opts.indent, 0)
  return table.concat(out)
end

-- Decoder ---------------------------------------------------------------

local function decodeError(s, pos, fmt, ...)
  local line = 1
  for _ in s:sub(1, pos):gmatch("\n") do line = line + 1 end
  error(string.format("json: %s at line %d (offset %d)", string.format(fmt, ...), line, pos), 0)
end

local function skipWhitespace(s, pos)
  local _, e = s:find("^[ \t\r\n]*", pos)
  return e + 1
end

local parseValue

local function parseString(s, pos)
  local out = {}
  local i = pos + 1
  while true do
    local c = s:sub(i, i)
    if c == "" then decodeError(s, i, "unterminated string") end
    if c == '"' then return table.concat(out), i + 1 end
    if c == "\\" then
      local e = s:sub(i + 1, i + 1)
      if e == "u" then
        local hex = s:sub(i + 2, i + 5)
        if not hex:match("^%x%x%x%x$") then decodeError(s, i, "bad \\u escape") end
        local cp = tonumber(hex, 16)
        i = i + 6
        if cp >= 0xd800 and cp <= 0xdbff then
          -- surrogate pair
          local low = s:sub(i, i + 5)
          local lo = low:match("^\\u(%x%x%x%x)$")
          if lo then
            cp = 0x10000 + ((cp - 0xd800) << 10) + (tonumber(lo, 16) - 0xdc00)
            i = i + 6
          end
        end
        out[#out + 1] = utf8.char(cp)
      else
        local m = ({ b = "\b", f = "\f", n = "\n", r = "\r", t = "\t",
                     ['"'] = '"', ["\\"] = "\\", ["/"] = "/" })[e]
        if not m then decodeError(s, i, "bad escape \\%s", e) end
        out[#out + 1] = m
        i = i + 2
      end
    else
      out[#out + 1] = c
      i = i + 1
    end
  end
end

local function parseNumber(s, pos)
  local numStr = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
  if not numStr or numStr == "" then decodeError(s, pos, "expected a number") end
  local n = tonumber(numStr)
  if not n then decodeError(s, pos, "malformed number %q", numStr) end
  return n, pos + #numStr
end

parseValue = function(s, pos)
  pos = skipWhitespace(s, pos)
  local c = s:sub(pos, pos)
  if c == "{" then
    local obj = {}
    pos = skipWhitespace(s, pos + 1)
    if s:sub(pos, pos) == "}" then return obj, pos + 1 end
    while true do
      pos = skipWhitespace(s, pos)
      if s:sub(pos, pos) ~= '"' then decodeError(s, pos, "expected a string key") end
      local key
      key, pos = parseString(s, pos)
      pos = skipWhitespace(s, pos)
      if s:sub(pos, pos) ~= ":" then decodeError(s, pos, "expected ':'") end
      local val
      val, pos = parseValue(s, pos + 1)
      obj[key] = val
      pos = skipWhitespace(s, pos)
      local d = s:sub(pos, pos)
      if d == "," then pos = pos + 1
      elseif d == "}" then return obj, pos + 1
      else decodeError(s, pos, "expected ',' or '}'") end
    end
  elseif c == "[" then
    local arr = {}
    pos = skipWhitespace(s, pos + 1)
    if s:sub(pos, pos) == "]" then return arr, pos + 1 end
    while true do
      local val
      val, pos = parseValue(s, pos)
      arr[#arr + 1] = val
      pos = skipWhitespace(s, pos)
      local d = s:sub(pos, pos)
      if d == "," then pos = pos + 1
      elseif d == "]" then return arr, pos + 1
      else decodeError(s, pos, "expected ',' or ']'") end
    end
  elseif c == '"' then
    return parseString(s, pos)
  elseif s:sub(pos, pos + 3) == "true" then
    return true, pos + 4
  elseif s:sub(pos, pos + 4) == "false" then
    return false, pos + 5
  elseif s:sub(pos, pos + 3) == "null" then
    return M.null, pos + 4
  elseif c == "" then
    decodeError(s, pos, "unexpected end of input")
  else
    return parseNumber(s, pos)
  end
end

--- Decode a JSON string. Raises on malformed input.
function M.decode(s)
  assert(type(s) == "string", "json.decode: expected a string")
  local value, pos = parseValue(s, 1)
  pos = skipWhitespace(s, pos)
  if pos <= #s then decodeError(s, pos, "trailing garbage") end
  return value
end

return M
