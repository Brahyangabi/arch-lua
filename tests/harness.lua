-- tests/harness.lua -- an intentionally tiny test harness.
--
-- No luarocks, no busted, no vendored framework: a config tool that cannot be
-- tested with the interpreter alone is a config tool nobody tests.

local H = {
  passed = 0,
  failed = 0,
  failures = {},
  case = "(no case)",
  LUA = "lua",
}

local function render(v, depth)
  depth = depth or 0
  local t = type(v)
  if t == "string" then return string.format("%q", v) end
  if t ~= "table" then return tostring(v) end
  if depth > 3 then return "{...}" end
  local parts = {}
  for _, k in ipairs((function()
    local keys = {}
    for kk in pairs(v) do keys[#keys + 1] = kk end
    return keys
  end)()) do
    parts[#parts + 1] = "[" .. render(k, depth + 1) .. "]=" .. render(v[k], depth + 1)
  end
  table.sort(parts)
  return "{" .. table.concat(parts, ", ") .. "}"
end
H.render = render

-- Independent deep equality: do not test the engine with the engine's own
-- helper, or a bug in it hides itself.
local function deepEq(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k, v in pairs(a) do
    if not deepEq(v, b[k]) then return false end
  end
  for k in pairs(b) do
    if a[k] == nil then return false end
  end
  return true
end
H.deepEq = deepEq

function H.describe(name, fn)
  local prev = H.case
  H.case = name
  fn()
  H.case = prev
end

function H.it(name, fn)
  local ok, err = pcall(fn)
  if ok then
    H.passed = H.passed + 1
  else
    H.failed = H.failed + 1
    H.failures[#H.failures + 1] = { name = H.case .. " :: " .. name, err = tostring(err) }
  end
end

local function fail(msg)
  error(msg, 3)
end

function H.ok(cond, label)
  if not cond then fail("expected truthy: " .. (label or "")) end
end

function H.eq(actual, expected, label)
  if not deepEq(actual, expected) then
    fail(string.format("%s\n    expected: %s\n    actual:   %s",
      label or "values differ", render(expected), render(actual)))
  end
end

function H.contains(haystack, needle, label)
  if type(haystack) ~= "string" or not haystack:find(needle, 1, true) then
    fail(string.format("%s\n    expected to contain: %s\n    actual: %s",
      label or "substring missing", render(needle), render(haystack)))
  end
end

--- Assert that fn() raises, and that the message contains `needle`.
function H.raises(fn, needle, label)
  local ok, err = pcall(fn)
  if ok then
    fail(string.format("%s\n    expected an error containing %s, but it succeeded",
      label or "missing error", render(needle)))
  end
  err = tostring(err)
  if needle and not err:find(needle, 1, true) then
    fail(string.format("%s\n    expected error containing: %s\n    actual error: %s",
      label or "wrong error", render(needle), render(err)))
  end
  return err
end

function H.run()
  local out = {}
  for _, f in ipairs(H.failures) do
    out[#out + 1] = "FAIL  " .. f.name .. "\n      " .. f.err:gsub("\n", "\n      ")
  end
  if #out > 0 then
    io.write(table.concat(out, "\n"), "\n\n")
  end
  io.write(string.format("%d passed, %d failed\n", H.passed, H.failed))
  return H.failed == 0 and 0 or 1
end

return H
