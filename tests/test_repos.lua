-- Repos: declaring a pacman repository so a package from it is not a hidden
-- precondition. The interesting cases are all about trust -- a stanza written
-- before its key is trusted breaks every later `pacman -Syu`, not only ours.

local H = require("harness")
local Helpers = require("helpers")
local Json = require("lib.json")

local FP = "EF925EA60F33D0CB85C44AD13056513887B78AEB"
local FP2 = "67BF8CA6DA181643C9723B4ED6C9442437365605"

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

local function profile(body)
  return "return {\n" .. BASE .. (body or "") .. "\n}\n"
end

local function chaotic(opts)
  opts = opts or {}
  return string.format([[
  config = {
    archLua = {
      hostName = "t",
      repos = {
        ["chaotic-aur"] = {
          servers = { "https://cdn-mirror.chaotic.cx/$repo/$arch" },
          sigLevel = "Required DatabaseOptional",
          fingerprints = { %q%s },
          keyserver = "hkps://keyserver.ubuntu.com",
        },
      },
    },
  },
]], FP, opts.second and (', "' .. FP2 .. '"') or "")
end

--- Fresh profile + fake root + fake pacman/pacman-key.
-- opts.keys = fingerprints to pretend are already in the keyring
-- opts.gnupg = false leaves the target without a keyring to inspect
-- opts.conf = initial /etc/pacman.conf
-- opts.prune = archLua.prune
local function sandbox(hostSrc, opts, fn)
  opts = opts or {}
  Helpers.withRepo({
    ["flake-or-init.lua"] = 'return { default = "t", hosts = { t = "hosts/t.lua" } }',
    ["hosts/t.lua"] = hostSrc,
  }, function(repo)
    local root = repo .. "/fakeroot"
    os.execute("mkdir -p " .. ("'" .. root .. "'"))
    local tools = Helpers.fakeTools(root)
    if opts.keys then
      local f = assert(io.open(tools.stateDir .. "/keys", "w"))
      f:write(table.concat(opts.keys, "\n") .. "\n")
      f:close()
    end
    if opts.plusPrune then
      local src = assert(io.open(repo .. "/hosts/t.lua", "r"))
      local text = src:read("a")
      src:close()
      text = text:gsub('hostName = "t",', 'hostName = "t",\n      prune = true,')
      local dst = assert(io.open(repo .. "/hosts/t.lua", "w"))
      dst:write(text)
      dst:close()
    end
    if opts.gnupg ~= false then
      os.execute("mkdir -p " .. ("'" .. root .. "/etc/pacman.d/gnupg'"))
    end
    if opts.conf then
      os.execute("mkdir -p " .. ("'" .. root .. "/etc'"))
      local f = assert(io.open(root .. "/etc/pacman.conf", "w"))
      f:write(opts.conf)
      f:close()
    end
    local env = { repo = repo, root = root, tools = tools }
    function env.read(rel)
      local f = io.open(root .. rel, "r")
      if not f then return nil end
      local content = f:read("a")
      f:close()
      return content
    end
    function env.write(rel, content)
      local path = root .. rel
      os.execute("mkdir -p '" .. path:match("^(.*)/[^/]*$") .. "'")
      local f = assert(io.open(path, "w"))
      f:write(content)
      f:close()
    end
    function env.cli(args)
      local out, code, err = Helpers.cli(args .. " --root-dir " .. root, repo,
        { ARCH_LUA_TOOLPATH = tools.toolPath })
      return out .. (err or ""), code, out
    end
    function env.actions()
      local _, code, stdout = env.cli("plan --json --diff")
      if code ~= 0 then error("plan failed: " .. tostring(stdout), 0) end
      return Json.decode(stdout).actions
    end
    fn(env)
  end)
end

local function findAction(actions, backend, op)
  for _, a in ipairs(actions) do
    if a.backend == backend and a.op == op then return a end
  end
  return nil
end

H.describe("repos", function()
  H.it("adds the stanza when the key is already trusted", function()
    sandbox(profile(chaotic()), { keys = { FP } }, function(env)
      local out, code = env.cli("plan --diff")
      H.eq(code, 0)
      H.contains(out, "add [chaotic-aur] to /etc/pacman.conf")
      H.ok(not out:find("import and trust", 1, true), "no key work when the key is there")

      local applyOut, applyCode = env.cli("apply --yes")
      H.eq(applyCode, 0)
      H.contains(applyOut, "added [chaotic-aur] to /etc/pacman.conf")

      local conf = env.read("/etc/pacman.conf")
      H.contains(conf, "# arch-lua: begin chaotic-aur")
      H.contains(conf, "[chaotic-aur]")
      H.contains(conf, "SigLevel = Required DatabaseOptional")
      H.contains(conf, "Server = https://cdn-mirror.chaotic.cx/$repo/$arch")
      H.contains(conf, "# arch-lua: end chaotic-aur")

      -- and applying twice changes nothing
      local again = env.actions()
      H.eq(#again, 0, "the second plan is empty")
    end)
  end)

  H.it("imports and signs the key before writing the stanza", function()
    sandbox(profile(chaotic({ second = true })), {}, function(env)
      local planText = env.cli("plan --diff")
      H.contains(planText, "import and trust 2 key(s) for chaotic-aur")
      H.contains(planText, "(blocked: the key is not trusted yet, so the stanza is not written)")

      local actions = env.actions()
      local keys = findAction(actions, "repos", "keys")
      local conf = findAction(actions, "repos", "conf")
      H.ok(keys ~= nil, "a key action is planned")
      H.ok(conf ~= nil, "a conf action is planned")
      H.ok(keys.priority < conf.priority, "the key comes first")
      H.ok(conf.blocked, "the stanza waits for the key")
      H.contains(conf.reason, "not trusted yet")

      local out, code = env.cli("apply --yes")
      H.eq(code, 1, "the blocked stanza is a failure, not a silent skip")
      H.contains(out, "FAILED")

      local keysFile = Helpers.state(env.tools, "keys")
      H.contains(keysFile, FP)
      local signed = Helpers.state(env.tools, "signed")
      H.contains(signed, FP)

      -- the file is untouched: nothing trusted, nothing added
      H.ok(env.read("/etc/pacman.conf") == nil, "/etc/pacman.conf was not created")
    end)
  end)

  H.it("a second apply finishes the job once the key is in", function()
    sandbox(profile(chaotic()), {}, function(env)
      env.cli("apply --yes")
      local out, code = env.cli("apply --yes")
      H.eq(code, 0)
      H.contains(out, "added [chaotic-aur] to /etc/pacman.conf")
      local conf = env.read("/etc/pacman.conf")
      H.contains(conf, "[chaotic-aur]")
    end)
  end)

  H.it("leaves a hand-written stanza alone", function()
    local existing = "[options]\nHoldPkg = pacman glibc\n\n[chaotic-aur]\nInclude = /etc/pacman.d/chaotic-mirrorlist\n"
    sandbox(profile(chaotic()), { keys = { FP }, conf = existing }, function(env)
      local confAction = findAction(env.actions(), "repos", "conf")
      H.ok(confAction == nil, "nothing to add")
      local out = env.cli("apply --yes")
      H.ok(env.read("/etc/pacman.conf") == existing, "the file is byte-identical")
      H.ok(not out:find("added %[chaotic%-aur%]"), "and nothing was reported as added")
    end)
  end)

  H.it("says so, instead of guessing, when there is no keyring to check", function()
    sandbox(profile(chaotic()), { gnupg = false }, function(env)
      local actions = env.actions()
      H.ok(findAction(actions, "repos", "conf") == nil, "no blind stanza")
      H.ok(findAction(actions, "repos", "keys") == nil, "no blind key import either")

      -- the note explains the silence, on stderr, so stdout stays machine-readable
      local text, code = env.cli("plan")
      H.eq(code, 0)
      H.contains(text, "no pacman keyring under")
    end)
  end)

  H.it("prune removes only the block arch-lua wrote", function()
    sandbox(profile(chaotic()), { keys = { FP }, plusPrune = true,
      conf = "[options]\nHoldPkg = pacman glibc\n" }, function(env)
      env.cli("apply --yes")
      H.contains(env.read("/etc/pacman.conf"), "[chaotic-aur]")

      -- drop the repo from the profile, keep prune on
      local dst = assert(io.open(env.repo .. "/hosts/t.lua", "w"))
      dst:write(profile('  config = { archLua = { hostName = "t", prune = true } },\n'))
      dst:close()

      local out, code = env.cli("apply --yes")
      H.eq(code, 0, out)
      H.contains(out, "removed [chaotic-aur] from /etc/pacman.conf")
      local after = env.read("/etc/pacman.conf")
      H.ok(not after:find("chaotic-aur", 1, true), "the block is gone")
      H.contains(after, "HoldPkg = pacman glibc")
    end)
  end)

  H.it("points out AUR packages a declared repo already ships", function()
    sandbox(profile([[
  config = {
    archLua = {
      hostName = "t",
      packages = { "niri" },
      aurPackages = { "noctalia", "equicord" },
      repos = {
        ["chaotic-aur"] = {
          servers = { "https://cdn-mirror.chaotic.cx/$repo/$arch" },
          fingerprints = { "]] .. FP .. [[" },
          keyserver = "hkps://keyserver.ubuntu.com",
        },
      },
    },
  },
]]), { keys = { FP } }, function(env)
      env.write("/.state/repo_chaotic-aur", "chaotic-aur noctalia 1.2.3-1\nchaotic-aur niri 25.05-1\n")
      local text = env.cli("plan")
      H.contains(text, "1 AUR package(s) already exist in a declared repo")
      H.contains(text, "noctalia [chaotic-aur]")
    end)
  end)

  H.it("does not warn when the repo does not have them", function()
    sandbox(profile([[
  config = {
    archLua = {
      hostName = "t",
      aurPackages = { "potato-launcher" },
      repos = {
        ["chaotic-aur"] = {
          servers = { "https://cdn-mirror.chaotic.cx/$repo/$arch" },
          fingerprints = { "]] .. FP .. [[" },
          keyserver = "hkps://keyserver.ubuntu.com",
        },
      },
    },
  },
]]), { keys = { FP } }, function(env)
      env.write("/.state/repo_chaotic-aur", "chaotic-aur noctalia 1.2.3-1\n")
      local text = env.cli("plan")
      H.ok(not text:find("already exist in a declared repo", 1, true), "no false alarm")
    end)
  end)

  H.it("reports a keyserver that is unreachable, and why", function()
    sandbox(profile(chaotic()), {}, function(env)
      local f = assert(io.open(env.tools.stateDir .. "/keyserver_down", "w"))
      f:write("1\n")
      f:close()

      local out, code = env.cli("apply --yes")
      H.eq(code, 1)
      H.contains(out, "could not import the chaotic-aur key")
      H.contains(out, "keyserver may be unreachable")
      H.ok(env.read("/etc/pacman.conf") == nil, "no stanza was written")
    end)
  end)
end)

H.describe("repos: declaration errors", function()
  -- validation lives in Plan.build, so evaluating is not enough
  local function errOf(reposSrc, needle)
    local src = 'return {\n' .. BASE .. 'config = { archLua = { hostName = "t", repos = '
      .. reposSrc .. ' } },\n}\n'
    return H.raises(function() Helpers.plan(Helpers.repo(src)) end, needle)
  end

  H.it("rejects a server that would look in the wrong directory", function()
    errOf('{ a = { servers = { "https://example.com/x86_64" } } }',
      "does not contain $repo")
  end)

  H.it("rejects a non-http server", function()
    errOf('{ a = { servers = { "ftp://example.com/$repo/$arch" } } }',
      "must be an http(s) URL")
  end)

  H.it("rejects a repo with no sources at all", function()
    errOf('{ a = { sigLevel = "Required" } }', "needs `servers` or `include`")
  end)

  H.it("rejects fingerprints without a keyserver", function()
    errOf('{ a = { servers = { "https://e.c/$repo/$arch" }, fingerprints = { "' .. FP .. '" } } }',
      "needs `keyserver`")
  end)

  H.it("rejects a truncated fingerprint", function()
    errOf('{ a = { servers = { "https://e.c/$repo/$arch" }, keyserver = "k", fingerprints = { "ABCD1234" } } }',
      "16 or 40 character hex")
  end)

  H.it("rejects an unknown key instead of ignoring it", function()
    errOf('{ a = { servers = { "https://e.c/$repo/$arch" }, serverss = {} } }',
      "unknown key 'serverss'")
  end)

  H.it("rejects a repo that redefines [options]", function()
    errOf('{ options = { servers = { "https://e.c/$repo/$arch" } } }', "not a usable repo name")
  end)

  H.it("refuses to share /etc/pacman.conf with a managed file", function()
    H.raises(function() return Helpers.plan(Helpers.repo(
      'return {\n' .. BASE .. [[
  config = {
    archLua = {
      hostName = "t",
      repos = { a = { servers = { "https://e.c/$repo/$arch" } } },
    },
    files = { ["/etc/pacman.conf"] = { text = "[options]\n" } },
  },
}
]])) end, "both claim /etc/pacman.conf")
  end)
end)
