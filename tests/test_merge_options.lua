local H = require("harness")
local Options = require("lib.options")
local Merge = require("lib.merge")
local types = require("lib.types")

local function def(value, prio, order, seq, origin)
  return {
    key = "a.x", value = value,
    prio = prio or 100, order = order or 1000,
    seq = seq or 1, conds = {},
    origin = origin or ("mod" .. (seq or 1) .. ".lua"),
  }
end

local function node(t, key)
  return { key = key or "a.x", type = t, children = {} }
end

H.describe("merge/priority", function()
  H.it("lower priority number wins for scalars", function()
    local v = Merge.apply(node(types.str), { def("normal", 100, 1000, 1), def("forced", 50, 1000, 2) })
    H.eq(v, "forced")
  end)

  H.it("mkDefault loses to a plain definition", function()
    local v = Merge.apply(node(types.str), { def("defaulted", 1000, 1000, 1), def("plain", 100, 1000, 2) })
    H.eq(v, "plain")
  end)

  H.it("mkForce replaces a merged list instead of appending", function()
    local v = Merge.apply(node(types.listOf(types.str)), {
      def({ "normal" }, 100, 1000, 1),
      def({ "forced" }, 50, 1000, 2),
    })
    H.eq(v, { "forced" })
  end)

  H.it("an mkDefault list is dropped when a normal definition exists", function()
    local v = Merge.apply(node(types.listOf(types.str)), {
      def({ "base" }, 1000, 1000, 1),
      def({ "host" }, 100, 1000, 2),
    })
    H.eq(v, { "host" })
  end)

  H.it("identical ties are not a conflict", function()
    local v = Merge.apply(node(types.str), { def("same", 100, 1000, 1), def("same", 100, 1000, 2) })
    H.eq(v, "same")
  end)

  H.it("reports every origin involved in a conflict", function()
    local err = H.raises(function()
      Merge.apply(node(types.str), {
        def("one", 100, 1000, 1, "hosts/a.lua"),
        def("two", 100, 1000, 2, "hosts/b.lua"),
      })
    end, "conflicting definitions for option 'a.x'")
    H.contains(err, "hosts/a.lua")
    H.contains(err, "hosts/b.lua")
    H.contains(err, "mkDefault")
  end)

  H.it("returns the definitions it actually used", function()
    local _, used = Merge.apply(node(types.str), {
      def("defaulted", 1000, 1000, 1), def("plain", 100, 1000, 2),
    })
    H.eq(#used, 1)
    H.eq(used[1].value, "plain")
  end)
end)

H.describe("merge/order", function()
  H.it("mkBefore lands first, mkAfter last", function()
    local v = Merge.apply(node(types.listOf(types.str)), {
      def({ "after" }, 100, 1500, 1),
      def({ "normal" }, 100, 1000, 2),
      def({ "before" }, 100, 500, 3),
    })
    H.eq(v, { "before", "normal", "after" })
  end)

  H.it("ties in order fall back to definition order", function()
    local v = Merge.apply(node(types.listOf(types.str)), {
      def({ "first" }, 100, 1000, 1),
      def({ "second" }, 100, 1000, 2),
    })
    H.eq(v, { "first", "second" })
  end)
end)

H.describe("merge/validation", function()
  H.it("names the offending origin and the type", function()
    local err = H.raises(function()
      Merge.apply(node(types.port), { def(70000, 100, 1000, 1, "hosts/bad.lua") })
    end, "invalid definition")
    H.contains(err, "hosts/bad.lua")
    H.contains(err, "expected a port")
    H.contains(err, "type is port")
  end)
end)

H.describe("options/declaration", function()
  local function reg()
    return Options.new()
  end

  H.it("accepts the { type = ... } form and the shorthand", function()
    local r = reg()
    Options.addModule(r, {
      a = { x = { type = types.str, default = "d" } },
      b = types.int,
    }, "m.lua")
    H.eq(Options.get(r, { "a", "x" }).type.name, "str")
    H.eq(Options.get(r, { "a", "x" }).default, "d")
    H.eq(Options.get(r, { "b" }).type.name, "int")
    H.ok(not Options.get(r, { "b" }).hasDefault)
  end)

  H.it("rejects unknown declaration keys (typo guard)", function()
    local r = reg()
    H.raises(function()
      Options.addModule(r, { a = { x = { type = types.str, defualt = "d" } } }, "m.lua")
    end, "unknown declaration key 'defualt'")
  end)

  H.it("rejects the same option declared with two types", function()
    local r = reg()
    Options.addModule(r, { a = { x = types.str } }, "one.lua")
    H.raises(function()
      Options.addModule(r, { a = { x = types.int } }, "two.lua")
    end, "declared twice with different types")
  end)

  H.it("allows an identical re-declaration", function()
    local r = reg()
    Options.addModule(r, { a = { x = { type = types.str, default = "d" } } }, "one.lua")
    Options.addModule(r, { a = { x = { type = types.str, default = "d" } } }, "two.lua")
    H.eq(Options.get(r, { "a", "x" }).default, "d")
  end)

  H.it("rejects a value that is also used as a group", function()
    local r = reg()
    Options.addModule(r, { a = types.str }, "one.lua")
    H.raises(function()
      Options.addModule(r, { a = { x = types.str } }, "two.lua")
    end, "both as a value and as a group")
  end)

  H.it("registers groups so they can be addressed", function()
    local r = reg()
    Options.addModule(r, { a = { b = { c = types.str } } }, "m.lua")
    H.ok(Options.get(r, { "a" }) ~= nil)
    H.ok(Options.isGroup(Options.get(r, { "a" })))
    H.ok(Options.isLeaf(Options.get(r, { "a", "b", "c" })))
  end)
end)
