-- Inputs: fetching a source tree, pinning the bytes that came back, and
-- importing a module out of it.
--
-- Everything here runs offline: the git inputs are local repositories created
-- with `git init` inside the test, so the same code path that would clone from
-- GitHub clones from /tmp. Nothing is mocked.

local H = require("harness")
local Helpers = require("helpers")
local Json = require("lib.json")
local Inputs = require("lib.inputs")
local Lock = require("lib.lock")

local function quote(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local function write(dir, rel, content)
  local abs = dir .. "/" .. rel
  local sub = abs:match("^(.*)/[^/]*$")
  if sub then os.execute("mkdir -p " .. quote(sub)) end
  local f = assert(io.open(abs, "w"))
  f:write(content)
  f:close()
end

--- A throwaway directory, removed when fn is done with it.
local function scratch(fn)
  local dir = os.tmpname()
  os.remove(dir)
  os.execute("mkdir -p " .. quote(dir))
  local ok, err = pcall(fn, dir)
  os.execute("rm -rf " .. quote(dir))
  if not ok then error(err, 0) end
end

--- A real git repository with one commit, offline.
local function gitRepo(dir, files, message)
  os.execute("rm -rf " .. quote(dir))
  os.execute("mkdir -p " .. quote(dir))
  local ok = os.execute(string.format(
    "cd %s && git init -q -b main . && git -c user.email=t@example.com "
    .. "-c user.name=t commit -q --allow-empty -m init", quote(dir)))
  assert(ok, "git init failed in " .. dir)
  for rel, content in pairs(files) do write(dir, rel, content) end
  os.execute(string.format(
    "cd %s && git add -A && git -c user.email=t@example.com -c user.name=t commit -qm %s",
    quote(dir), quote(message)))
end

local function head(dir)
  local pipe = assert(io.popen("git -C " .. quote(dir) .. " rev-parse HEAD"))
  local sha = pipe:read("a")
  pipe:close()
  return (sha:gsub("%s+$", ""))
end

local SHARED = [==[
return {
  options = {
    shared = { greeting = { type = types.str, default = "hello from the input" } },
  },
  config = {
    archLua = { packages = { "cowsay" } },
    files = {
      ["/etc/shared.conf"] = {
        text = function(cfg) return "greeting = " .. cfg.shared.greeting .. "\n" end,
        mode = "0644",
      },
    },
  },
}
]==]

local BASE = [==[
  options = {
    archLua = {
      hostName = { type = types.str },
      packages = { type = types.listOf(types.package), default = {} },
      stateDir = { type = types.path, default = "/var/lib/arch-lua" },
      runDir = { type = types.path, default = "/run/arch-lua" },
    },
    files = { type = types.attrsOf(types.attrs), default = {} },
    shared = { greeting = { type = types.str, default = "local" } },
  },
]==]

local function host(imports, extraConfig)
  return table.concat({
    "return {",
    "  imports = { " .. (imports or "") .. " },",
    BASE,
    "  config = { archLua = { hostName = \"t\" }" .. (extraConfig or "") .. " },",
    "}",
    "",
  }, "\n")
end

-- Parsing -----------------------------------------------------------------

H.describe("inputs/parse", function()
  H.it("knows the three kinds of input", function()
    local p = Inputs.parse("shared", { url = "path:../shared" }, "/repo")
    H.eq(p.kind, "path")
    H.eq(p.location, "../shared")

    p = Inputs.parse("shared", { url = "git+file:///srv/shared", rev = "main" }, "/repo")
    H.eq(p.kind, "git")
    H.eq(p.location, "file:///srv/shared")
    H.eq(p.ref, "main")

    p = Inputs.parse("shared", { url = "github:owner/repo" }, "/repo")
    H.eq(p.kind, "git")
    H.eq(p.location, "https://github.com/owner/repo.git")

    p = Inputs.parse("arch", { url = "https://archive.archlinux.org/repos" }, "/repo")
    H.eq(p.kind, "opaque")
    H.ok(not Inputs.fetchable(p), "a package mirror is not a source tree")
  end)

  H.it("describes an input the way the profile wrote it", function()
    H.eq(Inputs.describe(Inputs.parse("x", { url = "path:../shared" })), "path:../shared")
    H.eq(Inputs.describe(Inputs.parse("x", { url = "github:o/r", rev = "v1" })),
      "github:o/r#v1")
    H.eq(Inputs.describe(Inputs.parse("x", { url = "https://archive.archlinux.org/repos" })),
      "https://archive.archlinux.org/repos")
  end)

  H.it("rejects an input that cannot be resolved at all", function()
    H.raises(function() Inputs.parse("x", {}) end, "has no `url`")
    H.raises(function() Inputs.parse("x", "https://example.com") end, "must be a table")
    H.raises(function() Inputs.parse("x", { url = "path:" }) end, "names no directory")
  end)

  H.it("takes a full commit id as given, without asking the network", function()
    H.ok(Inputs.isCommit(string.rep("a", 40)))
    H.ok(not Inputs.isCommit("main"))
    H.ok(not Inputs.isCommit(string.rep("a", 12)))
  end)
end)

-- Tree digests ------------------------------------------------------------

H.describe("inputs/digest", function()
  H.it("is a function of the bytes, not of where they live", function()
    scratch(function(dir)
      write(dir .. "/a", "x.lua", "return 1\n")
      write(dir .. "/b", "x.lua", "return 1\n")
      H.eq(Inputs.digestTree(dir .. "/a"), Inputs.digestTree(dir .. "/b"))

      write(dir .. "/b", "x.lua", "return 2\n")
      H.ok(Inputs.digestTree(dir .. "/a") ~= Inputs.digestTree(dir .. "/b"),
        "a changed file changes the digest")
    end)
  end)

  H.it("ignores .git and sees the mode", function()
    scratch(function(dir)
      write(dir .. "/a", "x.lua", "return 1\n")
      write(dir .. "/b", "x.lua", "return 1\n")
      write(dir .. "/b", ".git/HEAD", "ref: refs/heads/main\n")
      H.eq(Inputs.digestTree(dir .. "/a"), Inputs.digestTree(dir .. "/b"),
        ".git is not part of the tree")

      os.execute("chmod +x " .. quote(dir .. "/b/x.lua"))
      H.ok(Inputs.digestTree(dir .. "/a") ~= Inputs.digestTree(dir .. "/b"),
        "an executable bit is part of the tree")
    end)
  end)
end)

-- Fetching ----------------------------------------------------------------

H.describe("inputs/fetch", function()
  H.it("clones a git input at the pinned commit and reuses the tree", function()
    scratch(function(dir)
      local repo = dir .. "/shared"
      gitRepo(repo, { ["modules/base.lua"] = SHARED }, "shared: first")
      local sha = head(repo)

      local resolver = Inputs.resolver({
        root = dir .. "/cfg",
        inputs = { shared = { url = "git+file://" .. repo, rev = "main" } },
        cache = dir .. "/cache",
      })

      local resolved, err = resolver:resolve("shared", {})
      H.ok(resolved ~= nil, tostring(err))
      H.eq(resolved.rev, sha, "the commit `main` pointed at")
      H.ok(resolved.sha256:match("^sha256:%x+$") ~= nil, "digest of the tree")
      H.ok(not resolved.cached, "the first fetch is a fetch")

      local again = resolver:resolve("shared", {})
      H.eq(again.sha256, resolved.sha256)
      H.ok(again.cached, "the second resolve reuses the cache")

      local tree = resolver:tree("shared")
      H.eq(Inputs.digestTree(tree), resolved.sha256)
    end)
  end)

  H.it("copies a path input, then notices when the directory moves", function()
    scratch(function(dir)
      local src = dir .. "/work"
      write(src, "modules/base.lua", SHARED)

      local resolver = Inputs.resolver({
        root = dir .. "/cfg",
        inputs = { work = { url = "path:" .. src } },
        cache = dir .. "/cache",
      })
      local resolved = assert(resolver:resolve("work"))
      H.eq(resolved.rev, nil, "a directory has no revision")

      -- the pin, then the working copy changes and the cache is gone
      local lock = Lock.build({ work = { url = "path:" .. src } },
        { work = resolved })
      os.execute("rm -rf " .. quote(dir .. "/cache"))
      write(src, "modules/base.lua", SHARED:gsub("hello from the input", "edited"))

      local second = Inputs.resolver({
        root = dir .. "/cfg",
        inputs = { work = { url = "path:" .. src } },
        lock = lock,
        cache = dir .. "/cache",
      })
      local _, err = second:resolve("work", {})
      H.ok(err ~= nil, "the digest no longer matches the pin")
      H.contains(err, "the source moved under the pin")
      H.contains(err, "run `arch-lua lock`")
    end)
  end)

  H.it("re-resolves after --update, and keeps the old pin without it", function()
    scratch(function(dir)
      local repo = dir .. "/shared"
      gitRepo(repo, { ["a.lua"] = "return 1\n" }, "one")
      local first = head(repo)

      local inputs = { shared = { url = "git+file://" .. repo, rev = "main" } }
      local r = Inputs.resolver({ root = dir .. "/cfg", inputs = inputs,
        cache = dir .. "/cache" })
      local pinned = r:record()

      gitRepo(repo, { ["a.lua"] = "return 2\n" }, "two")
      local second = head(repo)
      H.ok(second ~= first, "the repository moved")

      local kept = Inputs.resolver({ root = dir .. "/cfg", inputs = inputs,
        lock = Lock.build(inputs, pinned), cache = dir .. "/cache" })
      H.eq(kept:record().shared.rev, first, "without --update the pin holds")

      local updated = Inputs.resolver({ root = dir .. "/cfg", inputs = inputs,
        lock = Lock.build(inputs, pinned), cache = dir .. "/cache" })
      H.eq(updated:record(true).shared.rev, second, "--update follows the branch")
    end)
  end)
end)

-- Lock format -------------------------------------------------------------

H.describe("lock/resolved", function()
  local inputs = {
    shared = { url = "github:owner/shared", rev = "main" },
    arch = { url = "https://archive.archlinux.org/repos", date = "2026-01-01" },
  }
  local resolved = {
    shared = { kind = "git", rev = string.rep("a", 40), sha256 = "sha256:" .. string.rep("b", 64),
      url = "https://github.com/owner/shared.git" },
  }

  H.it("records the bytes next to the specification", function()
    local lock = Lock.build(inputs, resolved)
    H.eq(lock.version, 1)
    H.eq(lock.inputs.shared.resolved.rev, string.rep("a", 40))
    H.eq(lock.inputs.shared.resolved.sha256, resolved.shared.sha256)
    H.eq(lock.inputs.arch.resolved, nil,
      "an Arch mirror is pinned by its specification, and says so by having no resolved")
  end)

  H.it("reports a fetchable input that was never fetched", function()
    Helpers.withRepo({}, function(root)
      Lock.sync(root, inputs)
      local status = Lock.check(root, inputs)
      H.eq(status.status, "ok", "the specifications match")
      H.eq(status.unfetched, { "shared" })
      H.contains(Lock.describe(status), "1 not fetched")
    end)
  end)

  H.it("stops calling it unfetched once resolved is there", function()
    Helpers.withRepo({}, function(root)
      Lock.sync(root, inputs, resolved)
      local status = Lock.check(root, inputs)
      H.eq(status.unfetched, {})
      H.ok(not Lock.describe(status):find("not fetched"), Lock.describe(status))
    end)
  end)

  H.it("drops a stale resolved when the specification changes", function()
    Helpers.withRepo({}, function(root)
      Lock.sync(root, inputs, resolved)
      local lock = assert(Lock.read(root))
      H.ok(lock.inputs.shared.resolved ~= nil, "sanely written")

      local moved = { shared = { url = "github:owner/shared", rev = "other" } }
      local status = Lock.check(root, moved)
      H.eq(status.status, "stale")
      H.contains(table.concat(status.stale, ","), "spec changed")
    end)
  end)
end)

-- Imports from an input ---------------------------------------------------

H.describe("inputs/import", function()
  H.it("evaluates a module that lives in an input", function()
    scratch(function(dir)
      local repo = dir .. "/shared"
      gitRepo(repo, { ["modules/base.lua"] = SHARED }, "shared: base")

      local root = dir .. "/cfg"
      write(root, "flake-or-init.lua", table.concat({
        "return {",
        "  default = \"t\",",
        "  hosts = { t = \"hosts/t.lua\" },",
        "  inputs = { shared = { url = \"git+file://" .. repo .. "\", rev = \"main\" } },",
        "}",
        "",
      }, "\n"))
      write(root, "hosts/t.lua", host("\"input:shared/modules/base.lua\"",
        ", files = { [\"/etc/x.conf\"] = { text = \"x\\n\" } }"))

      local resolver = Inputs.resolver({
        root = root,
        inputs = { shared = { url = "git+file://" .. repo, rev = "main" } },
        cache = dir .. "/cache",
      })
      local Eval = require("lib.eval")
      local result = Eval.evaluate({ root = root, entry = "flake-or-init.lua",
        host = "t", inputs = resolver })

      H.eq(result.config.archLua.packages, { "cowsay" }, "the input's packages came through")
      H.eq(result.config.files["/etc/shared.conf"].text, "greeting = hello from the input\n")
      local names = {}
      for _, m in ipairs(result.modules) do names[#names + 1] = m.rel end
      H.contains(table.concat(names, " "), "input:shared/modules/base.lua")
    end)
  end)

  H.it("names an input that does not exist, with the ones that do", function()
    scratch(function(dir)
      local root = dir .. "/cfg"
      write(root, "flake-or-init.lua",
        'return { default = "t", hosts = { t = "hosts/t.lua" },\n'
        .. '  inputs = { shared = { url = "path:../nothing" } } }\n')
      write(root, "hosts/t.lua", host("\"input:sharedd/modules/base.lua\""))
      local resolver = Inputs.resolver({ root = root,
        inputs = { shared = { url = "path:../nothing" } }, cache = dir .. "/cache" })
      local Eval = require("lib.eval")
      local ok, err = pcall(Eval.evaluate, { root = root, entry = "flake-or-init.lua",
        host = "t", inputs = resolver })
      H.ok(not ok)
      H.contains(tostring(err), "no input named 'sharedd'")
      H.contains(tostring(err), "declared inputs: shared")
    end)
  end)

  H.it("refuses to import from an input that is not a source tree", function()
    scratch(function(dir)
      local root = dir .. "/cfg"
      write(root, "flake-or-init.lua",
        'return { default = "t", hosts = { t = "hosts/t.lua" },\n'
        .. '  inputs = { arch = { url = "https://archive.archlinux.org/repos" } } }\n')
      write(root, "hosts/t.lua", host("\"input:arch/modules/base.lua\""))
      local resolver = Inputs.resolver({
        root = root,
        inputs = { arch = { url = "https://archive.archlinux.org/repos" } },
        cache = dir .. "/cache",
      })
      local Eval = require("lib.eval")
      local ok, err = pcall(Eval.evaluate, { root = root, entry = "flake-or-init.lua",
        host = "t", inputs = resolver })
      H.ok(not ok)
      H.contains(tostring(err), "not fetchable")
    end)
  end)

  H.it("says so when the import needs an input but the caller passed none", function()
    scratch(function(dir)
      local root = dir .. "/cfg"
      write(root, "flake-or-init.lua", 'return { default = "t", hosts = { t = "hosts/t.lua" } }\n')
      write(root, "hosts/t.lua", host("\"input:shared/modules/base.lua\""))
      local Eval = require("lib.eval")
      local ok, err = pcall(Eval.evaluate, { root = root, entry = "flake-or-init.lua", host = "t" })
      H.ok(not ok)
      H.contains(tostring(err), "inputs are not available here")
    end)
  end)
end)

-- The commands ------------------------------------------------------------

H.describe("inputs/cli", function()
  local function cfg(dir, repo, extraInputs)
    local root = dir .. "/cfg"
    write(root, "flake-or-init.lua", table.concat({
      "return {",
      "  default = \"t\",",
      "  hosts = { t = \"hosts/t.lua\" },",
      "  inputs = {",
      "    shared = { url = \"git+file://" .. repo .. "\", rev = \"main\" },",
      extraInputs or "",
      "  },",
      "}",
      "",
    }, "\n"))
    write(root, "hosts/t.lua", host("\"input:shared/modules/base.lua\""))
    return root
  end

  local function cli(root, cache, args)
    local out, code, err = Helpers.cli(args .. " --repo " .. root, root,
      { ARCH_LUA_INPUTS_DIR = cache })
    return out, code, err or ""
  end

  H.it("lock pins the commit and the bytes, flake shows both", function()
    scratch(function(dir)
      local repo = dir .. "/shared"
      gitRepo(repo, { ["modules/base.lua"] = SHARED }, "shared")
      local root = cfg(dir, repo)
      local cache = dir .. "/cache"

      local out, code = cli(root, cache, "lock")
      H.eq(code, 0)
      H.contains(out, "pinned")
      H.contains(out, "shared")

      local lock = assert(Lock.read(root))
      H.eq(lock.inputs.shared.resolved.rev, head(repo))
      H.ok(lock.inputs.shared.resolved.sha256:match("^sha256:%x+$") ~= nil)

      out, code = cli(root, cache, "flake")
      H.eq(code, 0)
      H.contains(out, head(repo):sub(1, 8))
      H.contains(out, "cached")
    end)
  end)

  H.it("plan evaluates the import, and --override-input swaps it for a working copy", function()
    scratch(function(dir)
      local repo = dir .. "/shared"
      gitRepo(repo, { ["modules/base.lua"] = SHARED }, "shared")
      local root = cfg(dir, repo)
      local cache = dir .. "/cache"
      local fakeRoot = dir .. "/root"
      os.execute("mkdir -p " .. quote(fakeRoot))

      local out, code = cli(root, cache, "plan --root-dir " .. fakeRoot .. " --json")
      H.eq(code, 0)
      local manifest = Json.decode(out)
      H.eq(manifest.packages.explicit, { "cowsay" })

      local work = dir .. "/work"
      write(work, "modules/base.lua",
        SHARED:gsub("hello from the input", "hello from the working copy"))

      out, code = cli(root, cache, "eval --override-input shared=path:" .. work)
      H.eq(code, 0)
      local config = Json.decode(out)
      H.eq(config.files["/etc/shared.conf"].text, "greeting = hello from the working copy\n")

      out, code, err = cli(root, cache, "plan --root-dir " .. fakeRoot
        .. " --override-input shared=path:" .. work)
      H.contains(err, "input 'shared' overridden to path:" .. work)
    end)
  end)

  H.it("refuses an override that names no declared input", function()
    scratch(function(dir)
      local repo = dir .. "/shared"
      gitRepo(repo, { ["modules/base.lua"] = SHARED }, "shared")
      local root = cfg(dir, repo)
      local out, code, err = cli(root, dir .. "/cache",
        "plan --override-input nope=path:/tmp")
      H.ok(code ~= 0)
      H.contains(err, "not declared in the entry file's `inputs`")
      H.contains(err, "declared inputs: shared")
    end)
  end)

  H.it("warns about a fetchable input that was never fetched", function()
    scratch(function(dir)
      local repo = dir .. "/shared"
      gitRepo(repo, { ["modules/base.lua"] = SHARED }, "shared")
      local root = cfg(dir, repo)
      local cache = dir .. "/cache"

      -- a lock that pins the specification but knows nothing about the bytes
      Lock.sync(root, { shared = { url = "git+file://" .. repo, rev = "main" } })

      local _, _, err = cli(root, cache, "flake")
      H.contains(err, "")
      local out, code = cli(root, cache, "flake")
      H.eq(code, 0)
      H.contains(out, "not fetched yet")
    end)
  end)
end)

-- The pins travel with the manifest ---------------------------------------
--
-- A generation has to say which commits the config was evaluated with, or
-- "reproducible" is just a word: the profile is the same file, the input is
-- not the same tree.

H.describe("inputs/manifest", function()
  H.it("records the resolved pins, and the plan shows them", function()
    scratch(function(dir)
      local repo = dir .. "/shared"
      gitRepo(repo, { ["modules/base.lua"] = SHARED }, "shared")
      local root = dir .. "/cfg"
      write(root, "flake-or-init.lua", table.concat({
        "return {",
        "  default = \"t\",",
        "  hosts = { t = \"hosts/t.lua\" },",
        "  inputs = { shared = { url = \"git+file://" .. repo .. "\", rev = \"main\" } },",
        "}",
        "",
      }, "\n"))
      write(root, "hosts/t.lua", host("\"input:shared/modules/base.lua\""))
      local cache = dir .. "/cache"
      local fakeRoot = dir .. "/root"
      os.execute("mkdir -p " .. quote(fakeRoot))

      local _, code = Helpers.cli("lock --repo " .. root, root, { ARCH_LUA_INPUTS_DIR = cache })
      H.eq(code, 0)

      local out, code2 = Helpers.cli("plan --repo " .. root .. " --root-dir " .. fakeRoot
        .. " --json", root, { ARCH_LUA_INPUTS_DIR = cache })
      H.eq(code2, 0)
      local manifest = Json.decode(out)
      H.eq(manifest.inputs.shared.rev, head(repo))
      H.ok(manifest.inputs.shared.sha256:match("^sha256:%x+$") ~= nil)

      out, code2 = Helpers.cli("plan --repo " .. root .. " --root-dir " .. fakeRoot, root,
        { ARCH_LUA_INPUTS_DIR = cache })
      H.eq(code2, 0)
      H.contains(out, "inputs      shared @ " .. head(repo):sub(1, 8))
    end)
  end)

  H.it("leaves the manifest alone when there are no inputs", function()
    local Plan = require("lib.plan")
    local config = {
      archLua = { hostName = "t", packages = {} },
      files = {}, users = { users = {}, groups = {} },
      systemd = { services = {}, user = { services = {} } },
    }
    local built = Plan.build(config, { host = "t" })
    H.eq(built.manifest.inputs, nil, "an inputs-less profile keeps its old manifest hash")
  end)
end)

H.describe("inputs/relative-path", function()
  H.it("resolves `path:` against the repo root, not the shell's cwd", function()
    scratch(function(dir)
      local root = dir .. "/cfg"
      write(root, "flake-or-init.lua", table.concat({
        "return {",
        "  default = \"t\",",
        "  hosts = { t = \"hosts/t.lua\" },",
        "  inputs = { work = { url = \"path:../work\" } },",
        "}",
        "",
      }, "\n"))
      write(root, "hosts/t.lua", host("\"input:work/modules/base.lua\""))
      write(dir .. "/work", "modules/base.lua", SHARED)

      local cache = dir .. "/cache"
      -- cwd is /, which is *not* the repo: the input must still be found
      local out, code, err = Helpers.cli("eval --repo " .. root, "/",
        { ARCH_LUA_INPUTS_DIR = cache })
      H.eq(code, 0, err)
      H.contains(out, "hello from the input")
    end)
  end)
end)
