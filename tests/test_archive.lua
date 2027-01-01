-- archLua.archiveDate: pin every package to one Arch Linux Archive date.
--
-- A rolling release has no version number, so "this machine is on 2026-11-01"
-- has to be a date. The interesting cases are the ones where the pin has to
-- change something: the mirrorlist file, the pacman upgrade flags, and the
-- upgrade happening at all when nothing else in the profile moved.

local H = require("harness")
local Helpers = require("helpers")
local Json = require("lib.json")
local Plan = require("lib.plan")

--- A config that plans, with a date.
local function config(date)
  return {
    archLua = {
      hostName = "t",
      packages = { "git" },
      archiveDate = date,
    },
    files = {},
    users = { users = {}, groups = {} },
    systemd = { services = {}, user = { services = {} } },
  }
end

H.describe("archive/date", function()
  H.it("accepts a real date and rejects the rest, naming the option", function()
    local built = Plan.build(config("2026-11-01"), { host = "t" })
    H.eq(built.manifest.settings.archiveDate, "2026-11-01")

    H.raises(function() Plan.build(config("2026-13-01"), { host = "t" }) end,
      "month 13 does not exist")
    H.raises(function() Plan.build(config("2026-02-30"), { host = "t" }) end,
      "has no day 30")
    H.raises(function() Plan.build(config("2026-1-1"), { host = "t" }) end,
      "not YYYY-MM-DD")
    H.raises(function() Plan.build(config("20261101"), { host = "t" }) end,
      "not YYYY-MM-DD")
    H.raises(function() Plan.build(config(20261101), { host = "t" }) end,
      "must be a date string")
  end)

  H.it("knows about leap years", function()
    H.ok(Plan.build(config("2028-02-29"), { host = "t" }).manifest.settings.archiveDate
      == "2028-02-29", "2028 is a leap year")
    H.raises(function() Plan.build(config("2026-02-29"), { host = "t" }) end,
      "has no day 29")
    H.raises(function() Plan.build(config("2100-02-29"), { host = "t" }) end,
      "2100-02 has no day 29")
  end)

  H.it("an empty date is no pin at all", function()
    local built = Plan.build(config(""), { host = "t" })
    H.eq(built.manifest.settings.archiveDate, nil)
    for _, f in ipairs(built.manifest.files) do
      H.ok(f.path ~= "/etc/pacman.d/mirrorlist", "no mirrorlist is written")
    end
  end)
end)

H.describe("archive/mirrorlist", function()
  local built = Plan.build(config("2026-11-01"), { host = "t" })

  H.it("writes the dated mirrorlist, and says where it came from", function()
    local mirror
    for _, f in ipairs(built.manifest.files) do
      if f.path == "/etc/pacman.d/mirrorlist" then mirror = f end
    end
    H.ok(mirror ~= nil, "the mirrorlist is a managed file")
    H.eq(mirror.mode, "0644")
    H.eq(mirror.origin, "archLua.archiveDate")
    H.contains(mirror.text,
      "Server = https://archive.archlinux.org/repos/2026/11/01/$repo/os/$arch")
    H.contains(mirror.text, "Arch does not support partial")
  end)

  H.it("refuses to fight a hand-written mirrorlist", function()
    local c = config("2026-11-01")
    c.files["/etc/pacman.d/mirrorlist"] = { text = "Server = https://mirror.example/$repo\n" }
    H.raises(function() Plan.build(c, { host = "t" }) end,
      "both claim /etc/pacman.d/mirrorlist")
  end)

  H.it("promises only what it covers, and names the repos it does not", function()
    local c = config("2026-11-01")
    c.archLua.repos = {
      ["chaotic-aur"] = { servers = { "https://cdn-mirror.chaotic.cx/$repo/$arch" } },
    }
    local b = Plan.build(c, { host = "t" })
    local found = false
    for _, w in ipairs(b.warnings) do
      if w:find("pins the Arch mirrorlist only", 1, true) and w:find("chaotic%-aur") then
        found = true
      end
    end
    H.ok(found, "a third-party repo is not pinned, and the warning says so")
  end)
end)

H.describe("archive/render", function()
  H.it("shows the snapshot and the flags that make it real", function()
    local built = Plan.build(config("2026-11-01"), { host = "t" })
    local text = Plan.render(built)
    H.contains(text, "snapshot")
    H.contains(text, "2026-11-01")
    H.contains(text, "pacman -Syyuu")

    local unpinned = Plan.render(Plan.build(config(""), { host = "t" }))
    H.ok(not unpinned:find("snapshot", 1, true), "no snapshot line without a pin")
  end)
end)

H.describe("archive/pacman", function()
  local Reconcile = require("lib.reconcile")
  local Tools = require("lib.tools")

  local function planFor(date, previousDate, opts)
    local built = Plan.build(config(date), { host = "t" })
    local previous = nil
    if previousDate then
      previous = Plan.build(config(previousDate), { host = "t" }).manifest
      previous.host = "t"
    end
    local root = os.tmpname() .. "-archive-root"
    os.execute("mkdir -p '" .. root .. "/var/lib/pacman'")
    local ctx = Tools.new({ rootDir = root })
    local plan = Reconcile.plan(ctx, built.manifest,
      { previous = previous, noUpgrade = opts and opts.noUpgrade })
    return plan, built
  end

  local function sync(plan)
    for _, action in ipairs(plan.actions or {}) do
      if action.backend == "pacman" and action.op == "sync" then return action end
    end
    return nil
  end

  H.it("uses -Syyuu, because the pin is allowed to move backwards", function()
    local plan = planFor("2026-11-01", nil)
    local action = sync(plan)
    H.ok(action ~= nil, "a pinned machine syncs")
    H.eq(action.upgradeArgs, { "-Syyuu", "--noconfirm" })
    H.contains(action.command, "-Syyuu")
  end)

  H.it("still uses plain -Syu when the machine is not pinned", function()
    local action = sync(planFor("", nil))
    if action then
      H.eq(action.upgradeArgs, { "-Syu", "--noconfirm" })
    else
      H.ok(true, "nothing to install, so nothing to sync")
    end
  end)

  H.it("syncs when only the date moved, and explains why", function()
    local plan = planFor("2026-11-01", "2026-10-01")
    local action = sync(plan)
    H.ok(action ~= nil, "a moved pin is a change to converge")
    H.contains(tostring(action.reason), "2026-10-01 to 2026-11-01")
    H.contains(Reconcile.describe(action), "the snapshot moved")
  end)

  H.it("does not sync when the date is the same and nothing else changed", function()
    local plan = planFor("2026-11-01", "2026-11-01")
    H.ok(sync(plan) == nil, "an unchanged pin is not a reason to touch the system")
  end)

  H.it("says out loud that moving the date back downgrades everything", function()
    local root = os.tmpname() .. "-archive-root"
    os.execute("mkdir -p '" .. root .. "/var/lib/pacman'")
    local ctx = Tools.new({ rootDir = root })
    local manifest = Plan.build(config("2026-10-01"), { host = "t" }).manifest
    local previous = Plan.build(config("2026-11-01"), { host = "t" }).manifest
    Reconcile.plan(ctx, manifest, { previous = previous })
    local found = false
    for _, w in ipairs(ctx.warnings) do
      if w:find("moved backwards", 1, true) and w:find("downgraded", 1, true) then
        found = true
      end
    end
    H.ok(found, "a backwards pin is announced, not discovered during the install")
  end)

  H.it("honours --no-upgrade even when the pin moved", function()
    local plan = planFor("2026-11-01", "2026-10-01", { noUpgrade = true })
    H.ok(sync(plan) == nil, "--no-upgrade means no upgrade")
  end)
end)

H.describe("archive/apply", function()
  local BASE = [==[
  options = {
    archLua = {
      hostName = { type = types.str },
      packages = { type = types.listOf(types.package), default = {} },
      stateDir = { type = types.path, default = "/var/lib/arch-lua" },
      runDir = { type = types.path, default = "/run/arch-lua" },
      archiveDate = { type = types.str, default = "" },
    },
    files = { type = types.attrsOf(types.attrs), default = {} },
    users = {
      users = { type = types.attrsOf(types.attrs), default = {} },
      groups = { type = types.attrsOf(types.attrs), default = {} },
    },
    systemd = {
      services = { type = types.attrsOf(types.attrs), default = {} },
      user = { services = { type = types.attrsOf(types.attrs), default = {} } },
    },
  },
]==]

  local SOURCE = table.concat({
    "return {",
    BASE,
    "  config = {",
    "    archLua = { hostName = \"t\", packages = { \"git\" }, archiveDate = \"2026-11-01\" },",
    "  },",
    "}",
    "",
  }, "\n")

  H.it("writes the mirrorlist, installs through the archive, and records the date", function()
    Helpers.withRepo({
      ["flake-or-init.lua"] = 'return { default = "t", hosts = { t = "hosts/t.lua" } }',
      ["hosts/t.lua"] = SOURCE,
    }, function(repo)
      local root = repo .. "/fakeroot"
      os.execute("mkdir -p '" .. root .. "'")
      local tools = Helpers.fakeTools(root)

      local out, code, err = Helpers.cli("apply --yes --root-dir " .. root, repo,
        { ARCH_LUA_TOOLPATH = tools.toolPath })
      H.eq(code, 0, err)
      H.contains(out, "2026-11-01")

      local f = io.open(root .. "/etc/pacman.d/mirrorlist", "r")
      H.ok(f ~= nil, "the mirrorlist was written")
      local text = f:read("a")
      f:close()
      H.contains(text, "archive.archlinux.org/repos/2026/11/01")

      local log = Helpers.state(tools, "log")
      H.contains(log, "-Syyuu")

      local gen = io.open(root .. "/var/lib/arch-lua/generations/0001.json", "r")
      H.ok(gen ~= nil, "a generation was recorded")
      local record = Json.decode(gen:read("a"))
      gen:close()
      H.eq(record.manifest.settings.archiveDate, "2026-11-01")
    end)
  end)

  H.it("explains a signature failure as an age problem, with the way out", function()
    Helpers.withRepo({
      ["flake-or-init.lua"] = 'return { default = "t", hosts = { t = "hosts/t.lua" } }',
      ["hosts/t.lua"] = SOURCE,
    }, function(repo)
      local root = repo .. "/fakeroot"
      os.execute("mkdir -p '" .. root .. "'")
      local tools = Helpers.fakeTools(root)
      local f = assert(io.open(tools.stateDir .. "/sigfail", "w"))
      f:write("1\n")
      f:close()

      local out, code, err = Helpers.cli("apply --yes --root-dir " .. root, repo,
        { ARCH_LUA_TOOLPATH = tools.toolPath })
      H.ok(code ~= 0, "a failed downgrade is not reported as success")
      local all = (out or "") .. (err or "")
      H.contains(all, "signature")
      H.contains(all, "2026-11-01 snapshot")
      H.contains(all, "pacman -Sy archlinux-keyring")
      H.contains(all, "SigLevel = Optional")
    end)
  end)
end)
