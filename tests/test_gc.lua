-- Tests for `gc`: forgetting old generations and their backups, and the two
-- things it must never do -- remove the newest complete generation (the diff
-- baseline) or touch a generation inside the window.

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

local function profile(text)
  return "return {\n" .. BASE .. string.format([[
  config = {
    archLua = { hostName = "t", packages = {} },
    files = { ["/etc/thing.conf"] = { text = %q, mode = "0644" } },
  },
]], text) .. "\n}\n"
end

local function mkdir(path)
  os.execute("mkdir -p '" .. path .. "'")
end

local function write(path, content)
  local dir = path:match("^(.*)/[^/]*$")
  if dir then mkdir(dir) end
  local f = assert(io.open(path, "w"))
  f:write(content)
  f:close()
end

local function exists(path)
  local f = io.open(path, "r")
  if f then f:close() return true end
  return false
end

local function sandbox(hostSrc, fn)
  Helpers.withRepo({
    ["flake-or-init.lua"] = 'return { default = "t", hosts = { t = "hosts/t.lua" } }',
    ["hosts/t.lua"] = hostSrc,
  }, function(repo)
    local root = repo .. "/fakeroot"
    mkdir(root)
    local tools = Helpers.fakeTools(root)
    local env = { repo = repo, root = root, tools = tools }

    function env.profile(src)
      write(repo .. "/hosts/t.lua", src)
    end

    -- a generation written by hand: cheap, and it lets a test say whether the
    -- generation was complete without running twelve applies
    function env.generation(n, complete, bytes)
      write(string.format("%s/var/lib/arch-lua/generations/%04d.json", root, n),
        Json.encode({ schema = 1, generation = n, complete = complete, actions = {} }) .. "\n")
      local backup = string.format("%s/var/lib/arch-lua/backups/%04d/etc/thing.conf", root, n)
      write(backup, string.rep("x", bytes or 1024))
    end

    function env.generationFile(n)
      return string.format("%s/var/lib/arch-lua/generations/%04d.json", root, n)
    end

    function env.backupDir(n)
      return string.format("%s/var/lib/arch-lua/backups/%04d", root, n)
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
      return out .. (err or ""), code
    end

    fn(env)
  end)
end

H.describe("gc/retention", function()
  H.it("keeps the last N generations and forgets the rest, with their backups", function()
    sandbox(profile("a=1\n"), function(env)
      for n = 1, 12 do env.generation(n, true) end

      local out, code = env.cli("gc --keep 3 --yes")
      H.eq(code, 0, out)
      H.contains(out, "forget     generation(s) 0001, 0002, 0003, 0004, 0005, 0006, 0007, 0008, 0009")
      H.contains(out, "keeping    0010, 0011, 0012")
      H.contains(out, "frees about")

      for n = 1, 9 do
        H.ok(not exists(env.generationFile(n)), "generation " .. n .. " is gone")
        H.ok(not exists(env.backupDir(n)), "backups of generation " .. n .. " are gone")
      end
      for n = 10, 12 do
        H.ok(exists(env.generationFile(n)), "generation " .. n .. " is kept")
        H.ok(exists(env.backupDir(n)), "backups of generation " .. n .. " are kept")
      end
    end)
  end)

  H.it("always keeps the newest complete generation, even outside the window", function()
    sandbox(profile("a=1\n"), function(env)
      env.generation(1, true)
      env.generation(2, false)
      env.generation(3, false)
      env.generation(4, false)

      local out, code = env.cli("gc --keep 1 --yes")
      H.eq(code, 0, out)
      H.contains(out, "keeping    0001, 0004")
      H.contains(out, "newest complete one, and the baseline")
      H.ok(exists(env.generationFile(1)), "the baseline survives")
      H.ok(not exists(env.generationFile(2)))
      H.ok(not exists(env.generationFile(3)))
      H.ok(exists(env.generationFile(4)), "the newest survives")
    end)
  end)

  H.it("removes a backups directory whose generation never finished writing", function()
    sandbox(profile("a=1\n"), function(env)
      env.generation(1, true)
      env.generation(2, true)
      -- a run that died between making backups and writing the generation
      mkdir(env.backupDir(9))
      write(env.backupDir(9) .. "/etc/thing.conf", "half\n")

      local out, code = env.cli("gc --yes")
      H.eq(code, 0, out)
      H.contains(out, "remove     orphaned backup(s) 0009")
      H.ok(not exists(env.backupDir(9)))
      H.ok(exists(env.backupDir(2)), "a real generation is untouched")
    end)
  end)
end)

H.describe("gc/safety", function()
  H.it("forgets nothing on a dry run", function()
    sandbox(profile("a=1\n"), function(env)
      for n = 1, 3 do env.generation(n, true) end

      local out, code = env.cli("gc --keep 1 --dry-run")
      H.eq(code, 0, out)
      H.contains(out, "dry run")
      for n = 1, 3 do
        H.ok(exists(env.generationFile(n)), "generation " .. n .. " is still here")
      end
    end)
  end)

  H.it("asks first, and a no is a no", function()
    sandbox(profile("a=1\n"), function(env)
      for n = 1, 3 do env.generation(n, true) end

      local out, code = env.cli("gc --keep 1")
      H.eq(code, 1, out)
      H.contains(out, "aborted: nothing was forgotten")
      for n = 1, 3 do
        H.ok(exists(env.generationFile(n)), "generation " .. n .. " survived the prompt")
      end
    end)
  end)

  H.it("refuses a --keep that is not a number", function()
    sandbox(profile("a=1\n"), function(env)
      env.generation(1, true)
      local out, code = env.cli("gc --keep lots --yes")
      H.eq(code, 1)
      H.contains(out, "--keep wants a number, not 'lots'")
    end)
  end)

  H.it("says when there is nothing to forget", function()
    sandbox(profile("a=1\n"), function(env)
      env.generation(1, true)
      local out, code = env.cli("gc --yes")
      H.eq(code, 0, out)
      H.contains(out, "nothing to forget")
    end)
  end)
end)

H.describe("gc/end-to-end", function()
  H.it("forgets a real generation without breaking rollback of the one kept", function()
    sandbox(profile("a=1\n"), function(env)
      local _, code1 = env.cli("apply --yes")
      H.eq(code1, 0)
      env.profile(profile("a=2\n"))
      local _, code2 = env.cli("apply --yes")
      H.eq(code2, 0)

      local out, gcCode = env.cli("gc --keep 1 --yes")
      H.eq(gcCode, 0, out)
      H.ok(exists(env.generationFile(2)), "the newest generation survived")
      H.ok(not exists(env.generationFile(1)), "the older one is gone")

      -- the kept generation can still be rolled back: its backup is intact
      local rollbackOut, rollbackCode = env.cli("rollback --yes")
      H.eq(rollbackCode, 0, rollbackOut)
      H.eq(env.read("/etc/thing.conf"), "a=1\n")

      -- and the rollback wrote generation 3, which the next gc keeps
      local listOut = env.cli("generations")
      H.contains(listOut, "0003")
    end)
  end)
end)
