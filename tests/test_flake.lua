local H = require("harness")
local Helpers = require("helpers")
local FlakeRef = require("lib.flakeref")
local Lock = require("lib.lock")
local Json = require("lib.json")

H.describe("flakeref/parse", function()
  H.it("handles every accepted form", function()
    H.eq(FlakeRef.parse(".#desktop"), { path = ".", host = "desktop" })
    H.eq(FlakeRef.parse("#web"), { path = ".", host = "web" })
    H.eq(FlakeRef.parse("/srv/cfg#web"), { path = "/srv/cfg", host = "web" })
    H.eq(FlakeRef.parse("cfg#desktop"), { path = "cfg", host = "desktop" })
    H.eq(FlakeRef.parse("."), { path = ".", host = nil })
    H.eq(FlakeRef.parse("../cfg"), { path = "../cfg", host = nil })
    H.eq(FlakeRef.parse(nil), { path = nil, host = nil })
  end)

  H.it("rejects malformed references", function()
    H.raises(function() FlakeRef.parse("a#b#c") end, "more than one '#'")
    H.raises(function() FlakeRef.parse("a#") end, "selects no host")
    H.raises(function() FlakeRef.parse("a#not a host") end, "invalid host name")
  end)

  H.it("refuses to guess between two different hosts", function()
    H.eq(FlakeRef.pickHost({ host = "desktop" }, nil), "desktop")
    H.eq(FlakeRef.pickHost(nil, "web"), "web")
    H.eq(FlakeRef.pickHost({ host = "desktop" }, "desktop"), "desktop")
    H.eq(FlakeRef.pickHost({ host = nil }, "web"), "web")
    H.eq(FlakeRef.pickHost(nil, nil), nil)
    H.raises(function() FlakeRef.pickHost({ host = "desktop" }, "web") end,
      "two different hosts")
  end)
end)

H.describe("lock/format", function()
  local inputs = {
    archArchive = { url = "https://archive.archlinux.org/repos", date = "2026-01-01" },
  }

  H.it("digests are stable and order independent", function()
    local a = Lock.digest({ url = "u", date = "d" })
    local b = Lock.digest({ date = "d", url = "u" })
    H.eq(a, b)
    H.ok(a:match("^sha256:%x+$") ~= nil, "digest should be sha256 hex")
  end)

  H.it("builds a versioned table with one entry per input", function()
    local lock = Lock.build(inputs)
    H.eq(lock.version, 1)
    H.ok(lock.inputs.archArchive.digest:match("^sha256:"), "digest present")
    H.eq(lock.inputs.archArchive.spec.date, "2026-01-01")
  end)

  H.it("rejects a non-table input", function()
    H.raises(function() Lock.build({ bad = "https://example.com" }) end,
      "must be a table")
  end)

  H.it("reports missing, ok and stale states", function()
    Helpers.withRepo({ ["flake-or-init.lua"] = 'return { default = "t", hosts = {} }' }, function(root)
      H.eq(Lock.check(root, inputs).status, "missing")

      H.eq(Lock.sync(root, inputs), "created")
      H.eq(Lock.sync(root, inputs), "unchanged")
      H.eq(Lock.check(root, inputs).status, "ok")

      local changed = { archArchive = { url = inputs.archArchive.url, date = "2026-02-01" } }
      local status = Lock.check(root, changed)
      H.eq(status.status, "stale")
      H.contains(table.concat(status.stale, ","), "spec changed")

      H.eq(Lock.check(root, {}).status, "stale")
      H.contains(table.concat(Lock.check(root, {}).stale, ","), "no longer declared")
      H.eq(Lock.sync(root, {}), "overwritten")

      local f = assert(io.open(root .. "/arch-lua.lock", "r"))
      local content = f:read("a")
      f:close()
      H.eq(Json.decode(content).version, 1)
    end)
  end)

  H.it("notices a corrupt lock file", function()
    Helpers.withRepo({ ["arch-lua.lock"] = "{not json" }, function(root)
      local status = Lock.check(root, inputs)
      H.eq(status.status, "missing")
      H.contains(Lock.describe(status), "unreadable")
    end)
  end)
end)

H.describe("flake/cli", function()
  H.it("plan accepts .#host", function()
    local out, code = Helpers.cli("plan .#desktop --json")
    H.eq(code, 0)
    H.eq(Json.decode(out).host, "desktop")
  end)

  H.it("plan accepts a bare . for the repo", function()
    local out, code = Helpers.cli("plan . --json")
    H.eq(code, 0)
    H.eq(Json.decode(out).host, "desktop")
  end)

  H.it("an unknown host in the reference fails clearly", function()
    local out, code = Helpers.cliText("plan .#nope")
    H.eq(code, 1)
    H.contains(out, "unknown host 'nope'")
  end)

  H.it("conflicting host selections are refused", function()
    local out, code = Helpers.cliText("plan .#desktop --host laptop")
    H.eq(code, 1)
    H.contains(out, "two different hosts")
  end)

  H.it("flake reports default, hosts, inputs and lock state", function()
    local out, code = Helpers.cliText("flake")
    H.eq(code, 0)
    H.contains(out, "flake-or-init.lua")
    H.contains(out, "default")
    H.contains(out, "desktop -> hosts/desktop.lua")
    H.contains(out, "lock")
    H.contains(out, "up to date")
  end)

  H.it("lock writes and is idempotent", function()
    local out, code = Helpers.cliText("lock")
    H.eq(code, 0)
    H.contains(out, "unchanged")
  end)

  H.it("plan warns when the lock is stale", function()
    local files = Helpers.repo([[
return {
  options = {
    a = { x = { type = types.str, default = "d" } },
    archLua = {
      hostName = { type = types.str },
      packages = { type = types.listOf(types.package), default = {} },
      stateDir = { type = types.path, default = "/var/lib/arch-lua" },
      runDir = { type = types.path, default = "/run/arch-lua" },
    },
  },
  config = { archLua = { hostName = "t" } },
}
]])
    files["flake-or-init.lua"] = [[
return {
  default = "t",
  hosts = { t = "hosts/t.lua" },
  inputs = { archArchive = { url = "https://archive.archlinux.org/repos", date = "2026-01-01" } },
}
]]
    Helpers.withRepo(files, function(root)
      local out1, code1 = Helpers.cliText("check", root)
      H.eq(code1, 0) -- a missing lock warns, it does not block
      H.contains(out1, "is missing")
      -- once locked, plan is clean
      Helpers.cliText("lock", root)
      local out2, code2 = Helpers.cliText("check", root)
      H.eq(code2, 0)
      H.ok(not out2:find("stale", 1, true), "no stale warning after locking")

      -- changing an input makes the lock stale again
      local f = assert(io.open(root .. "/flake-or-init.lua", "w"))
      f:write([[
return {
  default = "t",
  hosts = { t = "hosts/t.lua" },
  inputs = { archArchive = { url = "https://archive.archlinux.org/repos", date = "2026-02-02" } },
}
]])
      f:close()
      local out3 = Helpers.cliText("check", root)
      H.contains(out3, "is stale")
      H.contains(out3, "arch-lua lock")
      H.ok(#out1 > 0, "first run should print something")
    end)
  end)
end)
