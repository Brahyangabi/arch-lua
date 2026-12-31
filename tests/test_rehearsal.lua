-- Rehearsal: `apply --root-dir DIR` as a normal user.
--
-- The tools that write into a target root chroot into it (`useradd --root`),
-- and chroot needs uid 0. Planning those actions anyway turns a rehearsal into
-- six red lines about a permission the rehearsal does not need. The rule here
-- is the same one pacman and systemd already follow: a target whose state
-- cannot be read or written is reported, not guessed at.

local H = require("harness")
local Helpers = require("helpers")

local PROFILE = [==[
  options = {
    archLua = {
      hostName = { type = types.str },
      packages = { type = types.listOf(types.package), default = {} },
      stateDir = { type = types.path, default = "/var/lib/arch-lua" },
      aurHelper = { type = types.str, default = "paru" },
      keepPackages = { type = types.listOf(types.package), default = {} },
      prune = { type = types.bool, default = false },
      repos = { type = types.attrs, default = {} },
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

local HOST = "return {\n" .. PROFILE .. [[
  config = {
    archLua = { hostName = "t" },
    users = {
      groups = { audio = {} },
      users = { brahyan = { groups = { "audio" }, shell = "/bin/zsh" } },
    },
  },
}
]]

local function isRoot()
  local pipe = io.popen("id -u")
  local out = pipe:read("a")
  pipe:close()
  return (out:gsub("%s+", "")) == "0"
end

H.describe("rehearsing accounts", function()
  H.it("plans no account changes it cannot perform", function()
    if isRoot() then return end  -- root can chroot, so the premise is different
    Helpers.withRepo({
      ["flake-or-init.lua"] = 'return { default = "t", hosts = { t = "hosts/t.lua" } }',
      ["hosts/t.lua"] = HOST,
    }, function(repo)
      local root = repo .. "/target"
      os.execute("mkdir -p '" .. root .. "/etc'")

      local Plan = require("lib.plan")
      local Eval = require("lib.eval")
      local Reconcile = require("lib.reconcile")
      local Tools = require("lib.tools")

      local result = Eval.evaluate({ root = repo, entry = "flake-or-init.lua", host = "t" })
      local built = Plan.build(result.config, { host = "t" })

      -- no toolPath: the host's real useradd, which cannot chroot as a user
      local ctx = Tools.new({ rootDir = root })
      local plan = Reconcile.plan(ctx, built.manifest, {})

      local accountActions = 0
      for _, action in ipairs(plan.actions) do
        if action.backend == "users" then accountActions = accountActions + 1 end
      end
      H.eq(accountActions, 0, "no useradd/groupadd is planned")

      local explained = false
      for _, warning in ipairs(ctx.warnings) do
        if warning:find("accounts cannot be written into", 1, true) then explained = true end
      end
      H.ok(explained, "the silence is explained on stderr")
      H.ok(not Tools.canWriteAccounts(ctx), "the context knows why")
    end)
  end)

  H.it("plans them when the tools can do the work", function()
    Helpers.withRepo({
      ["flake-or-init.lua"] = 'return { default = "t", hosts = { t = "hosts/t.lua" } }',
      ["hosts/t.lua"] = HOST,
    }, function(repo)
      local root = repo .. "/target"
      os.execute("mkdir -p '" .. root .. "/etc'")
      local tools = Helpers.fakeTools(root)

      local Plan = require("lib.plan")
      local Eval = require("lib.eval")
      local Reconcile = require("lib.reconcile")
      local Tools = require("lib.tools")

      local result = Eval.evaluate({ root = repo, entry = "flake-or-init.lua", host = "t" })
      local built = Plan.build(result.config, { host = "t" })

      local ctx = Tools.new({ rootDir = root, toolPath = tools.toolPath })
      local plan = Reconcile.plan(ctx, built.manifest, {})
      local ops = {}
      for _, action in ipairs(plan.actions) do
        if action.backend == "users" then ops[#ops + 1] = action.op end
      end
      H.contains(table.concat(ops, ","), "groupadd")
      H.contains(table.concat(ops, ","), "useradd")
    end)
  end)
end)
