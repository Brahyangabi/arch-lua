-- End-to-end tests for `rollback`: real CLI, real generations, real backups,
-- fake root and fake pacman. What matters is that the pre-images come back,
-- that what cannot be put back is named, and that a rollback is itself a
-- generation you can roll back.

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

-- one managed file, whose text the tests change between applies
local function versioned(text, extra)
  return profile(string.format([[
  config = {
    archLua = { hostName = "t", packages = { %s } },
    files = { ["/etc/thing.conf"] = { text = %q, mode = "0644" } },
  },
]], extra or '"git"', text))
end

local sandbox

local function fresh(hostSrc, fn)
  Helpers.withRepo({
    ["flake-or-init.lua"] = 'return { default = "t", hosts = { t = "hosts/t.lua" } }',
    ["hosts/t.lua"] = hostSrc,
  }, function(repo)
    local root = repo .. "/fakeroot"
    os.execute("mkdir -p '" .. root .. "'")
    local tools = Helpers.fakeTools(root)
    local env = {
      repo = repo,
      root = root,
      tools = tools,
    }
    function env.profile(src)
      local f = assert(io.open(repo .. "/hosts/t.lua", "w"))
      f:write(src)
      f:close()
    end
    function env.write(rel, content)
      local path = root .. rel
      local dir = path:match("^(.*)/[^/]*$")
      if dir then os.execute("mkdir -p '" .. dir .. "'") end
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
    function env.cli(args)
      local out, code, err = Helpers.cli(args .. " --root-dir " .. root, repo,
        { ARCH_LUA_TOOLPATH = tools.toolPath })
      return out .. (err or ""), code, out
    end
    function env.log()
      return Helpers.state(tools, "log")
    end
    function env.gen(n)
      local content = env.read(string.format("/var/lib/arch-lua/generations/%04d.json", n))
      if not content then return nil end
      return Json.decode(content)
    end
    fn(env)
  end)
end
sandbox = fresh

H.describe("rollback/files", function()
  H.it("puts back the file content the generation overwrote", function()
    sandbox(versioned("a=1\n"), function(env)
      local out1, code1 = env.cli("apply --yes")
      H.eq(code1, 0, out1)
      H.eq(env.read("/etc/thing.conf"), "a=1\n")

      env.profile(versioned("a=2\n"))
      local out2, code2 = env.cli("apply --yes")
      H.eq(code2, 0, out2)
      H.eq(env.read("/etc/thing.conf"), "a=2\n")

      local out, code = env.cli("rollback --yes")
      H.eq(code, 0, out)
      H.contains(out, "0002 undone, machine as of 0001")
      H.contains(out, "restore    /etc/thing.conf")
      H.eq(env.read("/etc/thing.conf"), "a=1\n", "the pre-image is back")

      local gen = env.gen(3)
      H.eq(gen.kind, "rollback")
      H.eq(gen.revertedTo, 1)
      H.eq(gen.complete, true)
      H.eq(gen.manifestHash, env.gen(1).manifestHash)
    end)
  end)

  H.it("reverts a range with `rollback N` and ends at that generation", function()
    sandbox(versioned("a=1\n"), function(env)
      env.cli("apply --yes")
      env.profile(versioned("a=2\n"))
      env.cli("apply --yes")
      env.profile(versioned("a=3\n"))
      local _, code3 = env.cli("apply --yes")
      H.eq(code3, 0)
      H.eq(env.read("/etc/thing.conf"), "a=3\n")

      local out, code = env.cli("rollback 1 --yes")
      H.eq(code, 0, out)
      H.contains(out, "0002, 0003 undone, machine as of 0001")
      H.eq(env.read("/etc/thing.conf"), "a=1\n")

      local gen = env.gen(4)
      H.eq(gen.revertedTo, 1)
      H.eq(#gen.reverted, 2)
      H.eq(gen.manifestHash, env.gen(1).manifestHash)
    end)
  end)

  H.it("removes a file the generation created, and leaves an edited one", function()
    sandbox(profile([[
  config = {
    archLua = { hostName = "t", packages = {} },
    files = { ["/etc/old.conf"] = { text = "old\n", mode = "0644" } },
  },
]]), function(env)
      local _, code1 = env.cli("apply --yes")
      H.eq(code1, 0)

      -- generation 2 adds two files, then the user edits one of them
      env.profile(profile([[
  config = {
    archLua = { hostName = "t", packages = {} },
    files = {
      ["/etc/old.conf"] = { text = "old\n", mode = "0644" },
      ["/etc/new.conf"] = { text = "new\n", mode = "0644" },
      ["/etc/kept.conf"] = { text = "kept\n", mode = "0644" },
    },
  },
]]))
      local _, code2 = env.cli("apply --yes")
      H.eq(code2, 0)
      env.write("/etc/kept.conf", "edited by hand\n")

      local out, code = env.cli("rollback --yes")
      H.eq(code, 0, out)
      H.contains(out, "remove     /etc/new.conf")
      H.eq(env.read("/etc/new.conf"), nil, "the created file is gone")
      H.eq(env.read("/etc/kept.conf"), "edited by hand\n", "a hand edit is not thrown away")
      H.contains(out, "edited since; left in place")
    end)
  end)

  H.it("says a file cannot be restored when its backup is gone", function()
    sandbox(versioned("a=1\n"), function(env)
      env.cli("apply --yes")
      env.profile(versioned("a=2\n"))
      env.cli("apply --yes")
      os.remove(env.root .. "/var/lib/arch-lua/backups/0002/etc/thing.conf")

      local out, code = env.cli("rollback --yes")
      H.eq(code, 1, "a rollback that cannot be whole does not claim success")
      H.contains(out, "cannot restore /etc/thing.conf")
      H.eq(env.read("/etc/thing.conf"), "a=2\n")
    end)
  end)

  H.it("dry run changes nothing", function()
    sandbox(versioned("a=1\n"), function(env)
      env.cli("apply --yes")
      env.profile(versioned("a=2\n"))
      env.cli("apply --yes")

      local out, code = env.cli("rollback --dry-run")
      H.eq(code, 0, out)
      H.contains(out, "dry run")
      H.eq(env.read("/etc/thing.conf"), "a=2\n")
      H.eq(env.gen(3), nil, "no generation was written")
    end)
  end)

  H.it("can be rolled back itself, because it saved what it replaced", function()
    sandbox(versioned("a=1\n"), function(env)
      env.cli("apply --yes")
      env.profile(versioned("a=2\n"))
      env.cli("apply --yes")
      env.cli("rollback --yes")
      H.eq(env.read("/etc/thing.conf"), "a=1\n")

      local out, code = env.cli("rollback --yes")
      H.eq(code, 0, out)
      H.eq(env.read("/etc/thing.conf"), "a=2\n", "forward again")
    end)
  end)
end)

H.describe("rollback/packages", function()
  H.it("downgrades a package the generation upgraded, from the cache", function()
    sandbox(versioned("a=1\n", '"pnpm"'), function(env)
      -- generation 1 saw pnpm 1.0-1
      env.write("/.state/versions", "pnpm 1.0-1\n")
      local _, code1 = env.cli("apply --yes")
      H.eq(code1, 0)

      -- generation 2 upgrades it and drops a cache entry for 1.1-1, but the
      -- old version is still in the cache
      env.write("/.state/versions", "pnpm 1.1-1\n")
      env.profile(versioned("a=2\n", '"pnpm"'))
      local _, code2 = env.cli("apply --yes")
      H.eq(code2, 0)
      os.execute("mkdir -p '" .. env.root .. "/var/cache/pacman/pkg'")
      env.write("/var/cache/pacman/pkg/pnpm-1.0-1-x86_64.pkg.tar.zst", "fake\n")
      os.execute("mkdir -p '" .. env.root .. "/var/cache/pacman/pkg'")
      env.write("/var/cache/pacman/pkg/pnpm-1.1-1-x86_64.pkg.tar.zst", "fake\n")

      local out, code = env.cli("rollback --yes --packages")
      H.eq(code, 0, out)
      H.contains(out, "downgrade  pnpm 1.1-1 -> 1.0-1")
      H.contains(env.log(), "pacman -U --noconfirm")
      H.contains(env.log(), "pnpm-1.0-1-x86_64.pkg.tar.zst")
      H.contains(Helpers.state(env.tools, "versions"), "pnpm 1.0-1")
    end)
  end)

  H.it("names the versions it cannot take back instead of pretending", function()
    sandbox(versioned("a=1\n", '"pnpm"'), function(env)
      env.write("/.state/versions", "pnpm 1.0-1\n")
      env.cli("apply --yes")

      env.write("/.state/versions", "pnpm 1.1-1\n")
      env.profile(versioned("a=2\n", '"pnpm"'))
      env.cli("apply --yes")

      local out, code = env.cli("rollback --yes --packages")
      H.eq(code, 1, "an incomplete rollback exits non-zero")
      H.contains(out, "cannot go back on pnpm: 1.0-1 is not in /var/cache/pacman/pkg")
      H.eq(env.read("/etc/thing.conf"), "a=1\n", "the files were still restored")
      H.ok(not env.log():find("pacman -U", 1, true))
    end)
  end)

  H.it("leaves package versions alone unless asked, and says how many", function()
    sandbox(versioned("a=1\n", '"git"'), function(env)
      env.write("/.state/versions", "git 2.0-1\n")
      env.cli("apply --yes")

      env.profile(versioned("a=2\n", '"git", "pnpm"'))
      local _, code2 = env.cli("apply --yes")
      H.eq(code2, 0)
      H.contains(Helpers.state(env.tools, "versions"), "pnpm 1.0-1")

      local out, code = env.cli("rollback --yes")
      H.eq(code, 0, out)
      H.contains(out, "package versions were left alone")
      H.contains(out, "1 installed since")
      H.contains(Helpers.state(env.tools, "versions"), "pnpm 1.0-1")
    end)
  end)
end)

H.describe("rollback/records", function()
  H.it("leaves alone what a generation written before per-file detail cannot prove", function()
    sandbox(profile([[
  config = {
    archLua = { hostName = "t", packages = {} },
    files = { ["/etc/new.conf"] = { text = "new\n", mode = "0644" } },
  },
]]), function(env)
      local _, code = env.cli("apply --yes")
      H.eq(code, 0)
      H.eq(env.read("/etc/new.conf"), "new\n")

      -- strip the detail an older arch-lua would never have written
      local path = env.root .. "/var/lib/arch-lua/generations/0001.json"
      local gen = Json.decode(env.read("/var/lib/arch-lua/generations/0001.json"))
      for _, a in ipairs(gen.actions or {}) do
        a.path, a.created, a.packages = nil, nil, nil
      end
      local f = assert(io.open(path, "w"))
      f:write(Json.encode(gen, { indent = 2 }))
      f:close()

      local out, rc = env.cli("rollback --yes")
      H.eq(rc, 0, out)
      H.contains(out, "predates per-file detail")
      H.eq(env.read("/etc/new.conf"), "new\n", "an unprovable deletion is not a deletion")
    end)
  end)

  H.it("leaves a baseline a following apply can plan against", function()
    sandbox(versioned("a=1\n"), function(env)
      env.cli("apply --yes")
      env.profile(versioned("a=2\n"))
      env.cli("apply --yes")
      local _, code = env.cli("rollback --yes")
      H.eq(code, 0)

      -- the profile still asks for a=2; apply must plan that, from the
      -- rolled-back state, without reinstalling everything
      local out, rc = env.cli("apply --dry-run")
      H.eq(rc, 0, out)
      H.contains(out, "update /etc/thing.conf")
    end)
  end)
end)

H.describe("rollback/safety", function()
  H.it("refuses a number that is not a generation", function()
    sandbox(versioned("a=1\n"), function(env)
      env.cli("apply --yes")
      local out, code = env.cli("rollback 7")
      H.eq(code, 1)
      H.contains(out, "generation 0001 is the newest one")
    end)
  end)

  H.it("works when the profile no longer evaluates", function()
    sandbox(versioned("a=1\n"), function(env)
      env.cli("apply --yes")
      env.profile(versioned("a=2\n"))
      env.cli("apply --yes")

      env.profile("return { broken = ")
      local out, code = env.cli("rollback --yes --repo " .. env.repo)
      H.eq(code, 0, out)
      H.contains(out, "did not evaluate")
      H.eq(env.read("/etc/thing.conf"), "a=1\n")
    end)
  end)

  H.it("says when there is nothing to revert", function()
    sandbox(versioned("a=1\n"), function(env)
      local out, code = env.cli("rollback")
      H.eq(code, 1)
      H.contains(out, "no generations in")
    end)
  end)
end)
