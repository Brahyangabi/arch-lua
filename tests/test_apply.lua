-- End-to-end tests for the reconciler: a real repository, the real CLI, the
-- real backends -- operating on a fake root, with fake pacman/systemctl/
-- useradd that keep state. Only the operating system is simulated; the code
-- path exercised is the one that will run on a real machine.

local H = require("harness")
local Helpers = require("helpers")
local Json = require("lib.json")

local BASE = [==[
  options = {
    archLua = {
      hostName = { type = types.str },
      packages = { type = types.listOf(types.package), default = {} },
      aurPackages = { type = types.listOf(types.package), default = {} },
      allowAur = { type = types.bool, default = true },
      prune = { type = types.bool, default = false },
      stateDir = { type = types.path, default = "/var/lib/arch-lua" },
      runDir = { type = types.path, default = "/run/arch-lua" },
      aurHelper = { type = types.str, default = "paru" },
      keepPackages = { type = types.listOf(types.package), default = {} },
    },
    flag = { type = types.bool, default = false },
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

local function profile(body)
  return "return {\n" .. BASE .. (body or "") .. "\n}\n"
end

local SIMPLE = profile([[
  config = {
    archLua = { hostName = "t", packages = { "git", "ripgrep" } },
    users = {
      groups = { wheel = {} },
      users = {
        alice = { groups = { "wheel" }, shell = "/bin/bash", comment = "Alice" },
      },
    },
    files = {
      ["/etc/thing.conf"] = { text = "a=1\n", mode = "0644" },
    },
    systemd = { services = { ["fstrim.timer"] = { enable = true } } },
  },
]])

--- Fresh repo + fake root + fake tools. fn(env) runs inside the sandbox.
local function sandbox(hostSrc, fn)
  Helpers.withRepo({
    ["flake-or-init.lua"] = 'return { default = "t", hosts = { t = "hosts/t.lua" } }',
    ["hosts/t.lua"] = hostSrc,
  }, function(repo)
    local root = repo .. "/fakeroot"
    os.execute("mkdir -p " .. ("'" .. root .. "'"))
    local tools = Helpers.fakeTools(root)
    local env = {
      repo = repo,
      root = root,
      tools = tools,
      ARCH_LUA_TOOLPATH = tools.toolPath,
    }
    function env.write(rel, content)
      local path = root .. rel
      os.execute("mkdir -p '" .. path:match("^(.*)/[^/]*$") .. "'")
      local f = assert(io.open(path, "w"))
      f:write(content)
      f:close()
    end
    function env.read(rel)
      local f = io.open(root .. rel, "r")
      if not f then return nil end
      local content = f:read("a")
      f:close()
      return content
    end
    -- returns combined text, exit code, and stdout alone (for --json)
    function env.cli(args)
      local out, code, err = Helpers.cli(args .. " --root-dir " .. root, repo,
        { ARCH_LUA_TOOLPATH = tools.toolPath })
      return out .. (err or ""), code, out
    end
    function env.log()
      return Helpers.state(tools, "log")
    end
    fn(env)
  end)
end

H.describe("apply/transaction", function()
  H.it("converges a fresh fake root and records a generation", function()
    sandbox(SIMPLE, function(env)
      local out, code = env.cli("apply --yes")
      H.eq(code, 0)
      H.contains(out, "generation 0001")

      H.eq(env.read("/etc/thing.conf"), "a=1\n")
      local group = env.read("/etc/group")
      H.contains(group, "wheel:")
      H.contains(group, "alice")
      H.contains(env.read("/etc/passwd"), "alice:x:1000")

      local log = env.log()
      H.contains(log, "pacman -Syu --noconfirm")
      H.contains(log, "pacman -S --needed --noconfirm git ripgrep")
      H.contains(log, "groupadd --root " .. env.root .. " wheel")
      H.contains(log, "useradd --root " .. env.root
        .. " -m -s /bin/bash -c Alice -G wheel alice")
      H.contains(log, "systemctl --root=" .. env.root .. " enable fstrim.timer")

      local gen = Json.decode(env.read("/var/lib/arch-lua/generations/0001.json"))
      H.eq(gen.generation, 1)
      H.eq(gen.complete, true)
      H.eq(gen.host, "t")
      H.eq(gen.manifest.files[1].path, "/etc/thing.conf")
      H.ok(gen.manifestHash:match("^%x%x%x%x") and #gen.manifestHash == 64,
        "manifest hash recorded")
      H.ok(#gen.actions >= 5, "action log recorded")
    end)
  end)

  H.it("is idempotent: a second apply changes nothing", function()
    sandbox(SIMPLE, function(env)
      env.cli("apply --yes")
      local out, code = env.cli("apply --yes")
      H.eq(code, 0)
      H.contains(out, "nothing to do: the system already matches this profile")
      -- no second generation was written
      local dir = env.root .. "/var/lib/arch-lua/generations"
      local pipe = io.popen("ls " .. ("'" .. dir .. "'"))
      local count = 0
      for _ in pipe:lines() do count = count + 1 end
      pipe:close()
      H.eq(count, 1)
    end)
  end)

  H.it("--dry-run changes nothing and writes no generation", function()
    sandbox(SIMPLE, function(env)
      local out, code = env.cli("apply --dry-run")
      H.eq(code, 0)
      H.contains(out, "would run")
      H.eq(env.read("/etc/thing.conf"), nil)
      H.eq(env.read("/var/lib/arch-lua/generations/0001.json"), nil)
    end)
  end)

  H.it("asks before applying and aborts on 'no'", function()
    sandbox(SIMPLE, function(env)
      -- stdin is closed in the harness, so the prompt reads EOF => abort
      local out, code = env.cli("apply")
      H.eq(code, 1)
      H.contains(out, "aborted")
      H.eq(env.read("/etc/thing.conf"), nil)
    end)
  end)
end)

H.describe("apply/files", function()
  H.it("names a declared package that no repository has", function()
    -- pacman aborts the whole transaction for one unknown target, so a typo
    -- must show up in the plan, not halfway through an install
    sandbox(profile([[
  config = { archLua = { hostName = "t", packages = { "git", "delta", "watch" } } },
]]), function(env)
      local f = assert(io.open(env.tools.stateDir .. "/allpackages", "w"))
      f:write("git\npacman\ngit-delta\n")
      f:close()

      local out = env.cli("plan")
      H.contains(out, "2 declared package(s) match no package")
      H.contains(out, "delta")
      H.contains(out, "watch")

      -- and nothing is invented to hide it
      H.ok(not out:find("install 2 package", 1, true), "the typo is reported, not installed")
    end)
  end)

  H.it("explains a file conflict pacman refuses to resolve on its own", function()
    sandbox(profile([[
  config = { archLua = { hostName = "t", packages = { "pnpm" } } },
]]), function(env)
      local f = assert(io.open(env.tools.stateDir .. "/conflict", "w"))
      f:write("/usr/bin/pnpm\n/usr/bin/pnpx\n")
      f:close()

      local out, code = env.cli("apply --yes")
      H.eq(code, 1, "the transaction failed")
      H.contains(out, "2 file(s) already exist and no package owns them")
      H.contains(out, "/usr/bin/pnpm")
      H.contains(out, "apply --overwrite '/usr/bin/pnpm*'")

      -- and the flag is a real one, not just advice
      local _, okCode = env.cli("apply --yes --overwrite '/usr/bin/pn*'")
      H.eq(okCode, 0)
      -- the fake logs the argv it received, after the shell stripped quoting
      H.contains(env.log(), "--overwrite /usr/bin/pn*")
    end)
  end)

  H.it("explains a conflict that stops the upgrade, not just the install", function()
    -- -Syu can hit the same unowned files, and it runs before --no-upgrade matters
    sandbox(profile([[
  config = { archLua = { hostName = "t", packages = { "pnpm" } } },
]]), function(env)
      local f = assert(io.open(env.tools.stateDir .. "/conflict-sync", "w"))
      f:write("/usr/bin/npm\n")
      f:close()

      local out, code = env.cli("apply --yes")
      H.eq(code, 1, "the transaction failed")
      H.contains(out, "upgrade failed: 1 file(s) already exist")
      H.contains(out, "apply --overwrite '/usr/bin/npm*'")
    end)

    -- and the same flag gets the upgrade past it, in one run
    sandbox(profile([[
  config = { archLua = { hostName = "t", packages = { "pnpm" } } },
]]), function(env)
      local f = assert(io.open(env.tools.stateDir .. "/conflict-sync", "w"))
      f:write("/usr/bin/npm\n")
      f:close()

      local out, code = env.cli("apply --yes --overwrite '/usr/bin/npm*'")
      H.eq(code, 0)
      H.ok(not out:find("upgrade failed", 1, true) and not out:find("install failed", 1, true),
        "neither half failed")
      H.contains(env.log(), "-Syu --noconfirm --overwrite /usr/bin/npm*")
    end)
  end)

  H.it("backs up the previous content before overwriting", function()
    sandbox(SIMPLE, function(env)
      env.write("/etc/thing.conf", "old=1\n")
      local out, code = env.cli("apply --yes")
      H.eq(code, 0)
      H.contains(out, "updated /etc/thing.conf")
      H.eq(env.read("/etc/thing.conf"), "a=1\n")
      H.eq(env.read("/var/lib/arch-lua/backups/0001/etc/thing.conf"), "old=1\n")
    end)
  end)

  H.it("repairs drift", function()
    sandbox(SIMPLE, function(env)
      env.cli("apply --yes")
      env.write("/etc/thing.conf", "tampered=1\n")
      local out, code = env.cli("apply --yes")
      H.eq(code, 0)
      H.contains(out, "updated /etc/thing.conf")
      H.eq(env.read("/etc/thing.conf"), "a=1\n")
      H.eq(env.read("/var/lib/arch-lua/backups/0002/etc/thing.conf"), "tampered=1\n")
    end)
  end)

  H.it("removes a file that is no longer declared", function()
    sandbox(SIMPLE, function(env)
      env.cli("apply --yes")
      -- rewrite the host without the file
      local f = assert(io.open(env.repo .. "/hosts/t.lua", "w"))
      f:write(profile([[
  config = {
    archLua = { hostName = "t", packages = { "git", "ripgrep" } },
    users = { groups = { wheel = {} },
              users = { alice = { groups = { "wheel" }, shell = "/bin/bash" } } },
    systemd = { services = { ["fstrim.timer"] = { enable = true } } },
  },
]]))
      f:close()
      local out, code = env.cli("apply --yes")
      H.eq(code, 0)
      H.contains(out, "no longer declared")
      H.eq(env.read("/etc/thing.conf"), nil)
      H.eq(env.read("/var/lib/arch-lua/backups/0002/etc/thing.conf"), "a=1\n")
    end)
  end)

  H.it("leaves a hand-edited file alone when it stops being declared", function()
    sandbox(SIMPLE, function(env)
      env.cli("apply --yes")
      env.write("/etc/thing.conf", "my own change\n")
      local f = assert(io.open(env.repo .. "/hosts/t.lua", "w"))
      f:write(profile([[
  config = { archLua = { hostName = "t", packages = { "git", "ripgrep" } } },
]]))
      f:close()
      local out, code = env.cli("apply --yes")
      H.eq(code, 0)
      H.contains(out, "edited by hand")
      H.eq(env.read("/etc/thing.conf"), "my own change\n")
    end)
  end)
end)

H.describe("apply/packages", function()
  H.it("installs missing packages with --needed after a full sync", function()
    sandbox(SIMPLE, function(env)
      env.cli("apply --yes")
      local log = env.log()
      local syncAt = log:find("pacman -Syu", 1, true)
      local installAt = log:find("pacman -S --needed", 1, true)
      H.ok(syncAt ~= nil and installAt ~= nil, "both commands ran")
      H.ok(syncAt < installAt, "sync must come before install")
      H.contains(log, "pacman -S --needed --noconfirm git ripgrep")
    end)
  end)

  H.it("promotes a declared package that is only installed as a dependency", function()
    sandbox(SIMPLE, function(env)
      -- alsa-plugins-style case: on disk, but not explicit, so `pacman -Qqen`
      -- does not list it. It must not be planned as an install.
      local f = assert(io.open(env.tools.stateDir .. "/deps", "w"))
      f:write("git\n")
      f:close()

      local _, code, json = env.cli("plan --diff --json")
      H.eq(code, 0)
      local install, promote
      for _, a in ipairs(Json.decode(json).actions) do
        if a.op == "install" then install = a end
        if a.op == "asexplicit" then promote = a end
      end
      H.ok(promote ~= nil, "an explicit-marking action is planned")
      H.ok(install == nil or not (install.packages and install.packages[1] == "git"),
        "git is not reinstalled")

      local out = env.cli("apply --yes")
      H.contains(out, "marked 1 package(s) explicit")
      H.contains(env.log(), "pacman -D --asexplicit --noconfirm git")
      H.contains(Helpers.state(env.tools, "explicit"), "git")
      H.ok(not Helpers.state(env.tools, "deps"):find("git", 1, true), "no longer a dependency")

      -- and it converges: nothing left to do about git
      local after, code2, json2 = env.cli("plan --diff --json")
      H.eq(code2, 0)
      for _, a in ipairs(Json.decode(json2).actions) do
        if a.op == "install" and a.packages then
          for _, p in ipairs(a.packages) do H.ok(p ~= "git", "git not reinstalled") end
        end
        H.ok(a.op ~= "asexplicit", "no second promotion: " .. tostring(after))
      end
    end)
  end)

  H.it("does not remove anything when prune is off", function()
    sandbox(profile([[
  config = { archLua = { hostName = "t", packages = { "git" } } },
]]), function(env)
      -- a package that is not declared but is installed
      local f = assert(io.open(env.tools.stateDir .. "/explicit", "w"))
      f:write("git\nfirefox\n")
      f:close()
      local out, code = env.cli("apply --yes")
      H.eq(code, 0)
      H.contains(out, "prune       no (additive)")
      H.ok(not env.log():find("pacman -Rns", 1, true), "no -Rns expected")
      H.contains(Helpers.state(env.tools, "explicit"), "firefox")
    end)
  end)

  H.it("removes undeclared packages with prune, and never the keep list", function()
    sandbox(profile([[
  config = {
    archLua = { hostName = "t", packages = { "git" }, prune = true,
                keepPackages = { "keepme" } },
  },
]]), function(env)
      local f = assert(io.open(env.tools.stateDir .. "/explicit", "w"))
      f:write("git\nfirefox\nkeepme\n")
      f:close()
      local out, code = env.cli("apply --yes")
      H.eq(code, 0)
      H.contains(out, "remove 1 package(s): firefox")
      H.contains(env.log(), "pacman -Rns --noconfirm firefox")
      local remaining = Helpers.state(env.tools, "explicit")
      H.ok(not remaining:find("firefox", 1, true), "firefox removed")
      H.contains(remaining, "keepme")
    end)
  end)

  H.it("skips package actions on a directory with no pacman database", function()
    sandbox(SIMPLE, function(env)
      os.execute("rm -rf " .. ("'" .. env.root .. "/var/lib/pacman'"))
      local out, code = env.cli("apply --yes")
      H.eq(code, 0)
      H.contains(out, "no pacman database")
      H.ok(not env.log():find("pacman -Syu", 1, true), "host pacman must not run")
      H.eq(env.read("/etc/thing.conf"), "a=1\n")
    end)
  end)

  H.it("rehearses a directory that is not a system without touching the host", function()
    sandbox(SIMPLE, function(env)
      os.execute(string.format("rm -rf '%s/etc' '%s/var/lib/pacman'",
        env.root, env.root))
      local out, code = env.cli("apply --yes")
      H.eq(code, 0)
      -- files are still written: that is the point of a rehearsal
      H.eq(env.read("/etc/thing.conf"), "a=1\n")
      local log = env.log()
      H.ok(not log:find("pacman -Syu", 1, true), "no host upgrade")
      H.ok(not log:find("groupadd", 1, true), "no host groups")
      H.ok(not log:find("systemctl", 1, true), "no host units")
      H.contains(out, "no pacman database")
      H.contains(out, "no /etc/systemd")
    end)
  end)

  H.it("--no-remove disables pruning for one run", function()
    sandbox(profile([[
  config = {
    archLua = { hostName = "t", packages = { "git" }, prune = true },
  },
]]), function(env)
      local f = assert(io.open(env.tools.stateDir .. "/explicit", "w"))
      f:write("git\nfirefox\n")
      f:close()
      local out, code = env.cli("apply --yes --no-remove")
      H.eq(code, 0)
      H.contains(out, "additive: --no-remove")
      H.ok(not env.log():find("pacman -Rns", 1, true), "no -Rns expected")
      H.contains(Helpers.state(env.tools, "explicit"), "firefox")
    end)
  end)
end)

H.describe("apply/users", function()
  H.it("adds only the missing supplementary groups on a second run", function()
    sandbox(SIMPLE, function(env)
      env.cli("apply --yes")
      -- drop the user from wheel by hand
      local group = env.read("/etc/group")
      local rewritten = group:gsub("(wheel:[^:]*:[^:]*:)[^\n]*", "%1")
      env.write("/etc/group", rewritten)
      local out, code = env.cli("apply --yes")
      H.eq(code, 0)
      H.contains(out, "add alice to wheel")
      H.contains(env.log(), "usermod --root " .. env.root .. " -aG wheel alice")
    end)
  end)

  H.it("reports a declared password as blocked instead of silently skipping it", function()
    sandbox(profile([[
  config = {
    archLua = { hostName = "t" },
    users = { users = { bob = { hashedPasswordFile = "secrets/bob.age" } } },
  },
]]), function(env)
      local out, code = env.cli("apply --yes")
      H.eq(code, 1)
      H.contains(out, "blocked")
      H.contains(out, "secrets backend")
      local gen = Json.decode(env.read("/var/lib/arch-lua/generations/0001.json"))
      H.eq(gen.complete, false)
    end)
  end)
end)

H.describe("apply/safety", function()
  H.it("refuses to run as a non-root user without --root-dir", function()
    sandbox(SIMPLE, function(env)
      local out, code = Helpers.cliText("apply --yes", env.repo,
        { ARCH_LUA_TOOLPATH = env.tools.toolPath })
      H.eq(code, 1)
      H.contains(out, "apply needs root")
    end)
  end)

  H.it("refuses to run while another apply holds the lock", function()
    sandbox(SIMPLE, function(env)
      local lockDir = env.root .. "/run/arch-lua/lock"
      os.execute("mkdir -p " .. ("'" .. lockDir .. "'"))
      local f = assert(io.open(lockDir .. "/pid", "w"))
      f:write("1\n")  -- pid 1 is always alive
      f:close()
      local out, code = env.cli("apply --yes")
      H.eq(code, 1)
      H.contains(out, "another arch-lua is running")
      H.eq(env.read("/etc/thing.conf"), nil)
    end)
  end)

  H.it("breaks a stale lock", function()
    sandbox(SIMPLE, function(env)
      local lockDir = env.root .. "/run/arch-lua/lock"
      os.execute("mkdir -p " .. ("'" .. lockDir .. "'"))
      local f = assert(io.open(lockDir .. "/pid", "w"))
      f:write("999999\n")  -- not a live pid
      f:close()
      local out, code = env.cli("apply --yes")
      H.eq(code, 0)
      H.contains(out, "stale lock")
    end)
  end)

  H.it("blocks on a failed assertion before doing anything", function()
    sandbox(profile([[
  config = { archLua = { hostName = "t" }, flag = false },
  assertions = { { assertion = function(cfg) return cfg.flag end, message = "x must be on" } },
]]), function(env)
      local out, code = env.cli("apply --yes")
      H.eq(code, 1)
      H.contains(out, "x must be on")
      H.eq(env.read("/etc/thing.conf"), nil)
    end)
  end)
end)

H.describe("apply/machine record", function()
  H.it("records what the machine is running in /etc/arch-lua", function()
    sandbox(SIMPLE, function(env)
      local _, code = env.cli("apply --yes")
      H.eq(code, 0)

      local active = env.read("/etc/arch-lua/active.lua")
      H.contains(active, "return {")
      local chunk = assert(load(active, "@active.lua"))
      local info = chunk()
      H.eq(info.host, "t")
      H.eq(info.generation, 1)
      H.eq(info.complete, true)
      H.ok(info.manifestHash ~= nil and #info.manifestHash == 64, "hash recorded")
      H.eq(info.repo, env.repo)

      local record = Json.decode(env.read("/etc/arch-lua/manifest.json"))
      H.eq(record.host, "t")
      H.eq(record.generation, 1)
      H.eq(record.manifest.files[1].path, "/etc/thing.conf")
      H.eq(record.complete, true)
    end)
  end)

  H.it("updates the record on every run, and never removes it", function()
    sandbox(SIMPLE, function(env)
      env.cli("apply --yes")
      env.write("/etc/thing.conf", "drift\n")     -- force a second generation
      H.eq(select(2, env.cli("apply --yes")), 0)
      local info = assert(load(env.read("/etc/arch-lua/active.lua"), "@a.lua"))()
      H.eq(info.generation, 2)
      H.eq(select(2, env.cli("apply --yes")), 0)   -- nothing to do
      H.eq(env.read("/etc/arch-lua/manifest.json") ~= nil, true)
    end)
  end)

  H.it("arch-lua machine reports it", function()
    sandbox(SIMPLE, function(env)
      env.cli("apply --yes")
      local out, code = env.cli("machine")
      H.eq(code, 0)
      H.contains(out, "t, generation 1 (complete)")
      local _, code2, json = env.cli("machine --json")
      H.eq(code2, 0)
      H.eq(Json.decode(json).generation, 1)
    end)
  end)

  H.it("says so plainly when there is no record", function()
    sandbox(SIMPLE, function(env)
      local out, code = env.cli("machine")
      H.eq(code, 1)
      H.contains(out, "no record")
    end)
  end)
end)

H.describe("apply/cli surface", function()
  H.it("plan --diff --json exposes the pending actions", function()
    sandbox(SIMPLE, function(env)
      local _, code, stdout = env.cli("plan --json --diff")
      H.eq(code, 0)
      local data = Json.decode(stdout)
      H.eq(data.manifest.host, "t")
      H.ok(#data.actions > 0, "actions should be listed")
      local ops = {}
      for _, a in ipairs(data.actions) do ops[a.op] = true end
      H.ok(ops.install, "install action")
      H.ok(ops.write, "file write action")
      H.ok(ops.enable, "systemd enable action")
    end)
  end)

  H.it("plan is read-only", function()
    sandbox(SIMPLE, function(env)
      env.cli("plan")
      H.eq(env.read("/etc/thing.conf"), nil)
      H.eq(env.read("/var/lib/arch-lua"), nil)
    end)
  end)

  H.it("generations lists what was applied", function()
    sandbox(SIMPLE, function(env)
      env.cli("apply --yes")
      local out, code = env.cli("generations")
      H.eq(code, 0)
      H.contains(out, "0001")
      H.contains(out, "t")
      local _, code2, json = env.cli("generations --json")
      H.eq(code2, 0)
      local gens = Json.decode(json)
      H.eq(gens[1].generation, 1)
      H.eq(gens[1].complete, true)
    end)
  end)
end)
