local H = require("harness")
local types = require("lib.types")

local function ctx(path)
  return {
    path = path or "test.opt",
    fail = function(fmt, ...) error(string.format(fmt, ...), 0) end,
  }
end

local function ok(t, v) return t.check(v) == nil end
local function bad(t, v) return t.check(v) ~= nil end

H.describe("types/check", function()
  H.it("scalars", function()
    H.ok(ok(types.bool, true))
    H.ok(bad(types.bool, "true"))
    H.ok(ok(types.float, 1.2))
    H.ok(ok(types.float, 1))
    H.ok(bad(types.float, "1.2"))
    H.ok(ok(types.int, 3))
    H.ok(bad(types.int, 3.5))
    H.ok(bad(types.int, "3"))
    H.ok(ok(types.str, ""))
    H.ok(bad(types.str, 1))
    H.ok(ok(types.port, 0))
    H.ok(ok(types.port, 65535))
    H.ok(bad(types.port, 65536))
    H.ok(bad(types.port, -1))
  end)

  H.it("package names reject whitespace", function()
    H.ok(ok(types.package, "sway"))
    H.ok(bad(types.package, ""))
    H.ok(bad(types.package, "two words"))
  end)

  H.it("enums report the allowed values", function()
    local e = types.enum({ "Mod4", "Mod1" })
    H.ok(ok(e, "Mod4"))
    H.ok(bad(e, "Mod3"))
    H.contains(e.check("Mod3"), "Mod4, Mod1")
  end)

  H.it("lists validate their elements and name the index", function()
    local t = types.listOf(types.package)
    H.ok(ok(t, { "a", "b" }))
    H.ok(ok(t, {}))
    H.ok(bad(t, "a"))
    H.contains(t.check({ "ok", "not ok" }), "element 2")
  end)

  H.it("attrsets accept {} but not non-empty lists", function()
    H.ok(ok(types.attrs, {}))
    H.ok(ok(types.attrs, { a = 1 }))
    H.ok(bad(types.attrs, { 1, 2, 3 }))
    H.ok(bad(types.attrs, "x"))
  end)

  H.it("attrsOf validates each value", function()
    local t = types.attrsOf(types.str)
    H.ok(ok(t, { a = "x" }))
    H.ok(bad(t, { a = 1 }))
    H.contains(t.check({ a = 1 }), 'attribute "a"')
  end)

  H.it("nullOr accepts the null sentinel", function()
    local Json = require("lib.json")
    local t = types.nullOr(types.str)
    H.ok(ok(t, Json.null))
    H.ok(ok(t, "x"))
    H.ok(bad(t, 1))
  end)

  H.it("oneOf accepts any match", function()
    local t = types.oneOf({ types.int, types.str })
    H.ok(ok(t, 1))
    H.ok(ok(t, "x"))
    H.ok(bad(t, true))
  end)
end)

H.describe("types/merge", function()
  H.it("lines join with a newline", function()
    H.eq(types.lines.merge("a", "b"), "a\nb")
    H.eq(types.lines.merge("", "b"), "b")
    H.eq(types.lines.merge("a\n", ""), "a")
  end)

  H.it("lists concatenate in order", function()
    H.eq(types.listOf(types.str).merge({ "a" }, { "b", "c" }), { "a", "b", "c" })
  end)

  H.it("attrsets merge recursively", function()
    local merged = types.attrs.merge({ a = { x = 1 } }, { a = { y = 2 } }, ctx())
    H.eq(merged, { a = { x = 1, y = 2 } })
  end)

  H.it("attrsOf merges per key when the element type merges", function()
    local t = types.attrsOf(types.attrs)
    local merged = t.merge({ f = { text = "x" } }, { f = { mode = "0600" } }, ctx())
    H.eq(merged.f, { text = "x", mode = "0600" })
  end)

  H.it("attrsOf refuses a silent overwrite for non-mergeable elements", function()
    local t = types.attrsOf(types.str)
    H.eq(t.merge({ a = "x" }, { a = "x" }), { a = "x" }) -- identical is fine
    H.raises(function() return t.merge({ a = "x" }, { a = "y" }, ctx("files")) end,
      "conflicts")
  end)

  H.it("isType recognises declarations", function()
    H.ok(types.isType(types.str))
    H.ok(not types.isType({ type = types.str }))
    H.ok(not types.isType("str"))
  end)
end)
