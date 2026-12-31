local H = require("harness")
local U = require("lib.util")

H.describe("util/paths", function()
  H.it("renders bare and quoted keys", function()
    H.eq(U.pathString({ "a", "b" }), "a.b")
    H.eq(U.pathString({ "files", "/etc/sway/config" }), 'files."/etc/sway/config"')
    H.eq(U.pathString({ "systemd", "fstrim.timer" }), 'systemd."fstrim.timer"')
  end)

  H.it("round-trips through splitPath", function()
    for _, path in ipairs({
      { "a", "b", "c" },
      { "files", "/etc/x" },
      { "systemd", "user", "services", "sway bg" },
    }) do
      H.eq(U.splitPath(U.pathString(path)), path)
    end
  end)

  H.it("rejects an unterminated quote", function()
    H.raises(function() U.splitPath('files."/etc') end, "unterminated quote")
  end)
end)

H.describe("util/tables", function()
  H.it("distinguishes empty tables from lists", function()
    H.ok(U.isArray({}), "empty counts as an array for iteration")
    H.ok(not U.isNonEmptyArray({}))
    H.ok(U.isNonEmptyArray({ 1, 2 }))
    H.ok(not U.isArray({ a = 1 }))
    H.ok(not U.isArray({ 1, x = 2 }), "mixed keys are not an array")
  end)

  H.it("sorts keys deterministically", function()
    H.eq(U.sortedKeys({ c = 1, a = 2, b = 3 }), { "a", "b", "c" })
  end)

  H.it("deep merges attrsets without mutating inputs", function()
    local a = { x = { one = 1 }, keep = true }
    local b = { x = { two = 2 } }
    H.eq(U.deepMerge(a, b), { x = { one = 1, two = 2 }, keep = true })
    H.eq(a, { x = { one = 1 }, keep = true })
  end)

  H.it("compares structurally", function()
    H.ok(U.deepEqual({ a = { 1, 2 } }, { a = { 1, 2 } }))
    H.ok(not U.deepEqual({ a = 1 }, { a = 1, b = 2 }))
    H.ok(not U.deepEqual({ a = 1 }, { a = "1" }))
  end)

  H.it("formats byte counts", function()
    H.eq(U.humanBytes(37), "37 B")
    H.eq(U.humanBytes(2048), "2.0 KiB")
  end)

  H.it("makes paths repo-relative", function()
    H.eq(U.relativeTo("/repo", "/repo/hosts/a.lua"), "hosts/a.lua")
    H.eq(U.relativeTo("/repo", "/elsewhere/a.lua"), "/elsewhere/a.lua")
  end)
end)
