local H = require("harness")
local Helpers = require("helpers")
local Json = require("lib.json")

local function quote(text)
  return "'" .. text:gsub("'", "'\\''") .. "'"
end

H.describe("cli", function()
  H.it("plan --json emits a parseable manifest for the bundled host", function()
    local out, code = Helpers.cli("plan --json")
    H.eq(code, 0)
    local m = Json.decode(out)
    H.eq(m.host, "desktop")
    H.ok(#m.packages.explicit > 0, "packages should not be empty")
    H.ok(#m.files >= 3, "expected at least 3 managed files")
  end)

  H.it("works when PWD is gone, which is what sudo does to it", function()
    -- sudo's env_reset drops PWD; the cwd must come from the kernel, not the
    -- environment, or every path becomes relative
    local dir = os.tmpname() .. "-cfg"
    os.execute("cp -r " .. quote(H.REPO .. "/examples/cachyos-niri") .. " " .. quote(dir))
    local cmd = string.format("cd %s && env -u PWD %s %s plan 2>&1",
      quote(dir), quote(H.LUA), quote(H.REPO .. "/bin/arch-lua"))
    local pipe = assert(io.popen(cmd))
    local out = pipe:read("a")
    local ok = pipe:close()
    os.execute("rm -rf " .. quote(dir))
    H.ok(ok, "exit status")
    H.contains(out, "arch-lua plan -- host cachyos")
    H.ok(not out:find("/hosts/cachyos.lua", 1, true), "no root-relative path")
  end)

  H.it("says which directory a --repo points at when it has no entry file", function()
    local out, code = Helpers.cliText("plan --repo " .. quote("/nonexistent-profile"))
    H.eq(code, 1)
    H.contains(out, "no flake-or-init.lua in /nonexistent-profile (from --repo)")
  end)

  H.it("runs through a symlink, and says so if the code is not there", function()
    local dir = os.tmpname() .. "-bin"
    os.execute("mkdir -p " .. quote(dir))
    os.execute("ln -sf " .. quote(H.REPO .. "/bin/arch-lua") .. " " .. quote(dir .. "/arch-lua"))

    local pipe = assert(io.popen(quote(H.LUA) .. " " .. quote(dir .. "/arch-lua") .. " version"))
    local out = pipe:read("a")
    local ok = pipe:close()
    H.ok(ok, "the symlinked launcher exits 0")
    H.contains(out, "arch-lua ")

    -- the same file with nothing to find: a copy is not an install
    local orphan = os.tmpname() .. "-orphan"
    os.execute("mkdir -p " .. quote(orphan))
    os.execute("cp " .. quote(H.REPO .. "/bin/arch-lua") .. " " .. quote(orphan .. "/arch-lua"))
    local bad = assert(io.popen(quote(H.LUA) .. " " .. quote(orphan .. "/arch-lua") .. " version 2>&1"))
    local why = bad:read("a")
    local badOk = bad:close()
    H.ok(not badOk, "a copy without lib/ fails")
    H.contains(why, "cannot find lib/cli.lua")
    H.contains(why, "point a symlink at it")

    os.execute("rm -rf " .. quote(dir) .. " " .. quote(orphan))
  end)

  H.it("plan renders a human summary", function()
    local out, code = Helpers.cliText("plan")
    H.eq(code, 0)
    H.contains(out, "arch-lua plan -- host desktop")
    H.contains(out, "dry run")
  end)

  H.it("hosts lists the entry file contents", function()
    local out, code = Helpers.cliText("hosts")
    H.eq(code, 0)
    H.contains(out, "desktop")
    H.contains(out, "hosts/desktop.lua")
    H.contains(out, "(default)")
  end)

  H.it("options lists declarations with types", function()
    local out, code = Helpers.cliText("options")
    H.eq(code, 0)
    H.contains(out, "archLua.hostName")
    H.contains(out, "services.sway.gaps")
    H.contains(out, "port")
  end)

  H.it("check evaluates assertions", function()
    local out, code = Helpers.cliText("check")
    H.eq(code, 0)
    H.contains(out, "0 assertion failures")
  end)

  H.it("eval --defs shows provenance", function()
    local out, code = Helpers.cliText("eval --defs")
    H.eq(code, 0)
    H.contains(out, "modules/base.lua")
    H.contains(out, "priority")
  end)

  H.it("an unknown host fails with a helpful message", function()
    local out, code = Helpers.cliText("plan --host nope")
    H.eq(code, 1)
    H.contains(out, "unknown host 'nope'")
    H.contains(out, "known hosts: desktop")
  end)

  H.it("an unknown command exits 2", function()
    local out, code = Helpers.cliText("frobnicate")
    H.eq(code, 2)
    H.contains(out, "unknown command 'frobnicate'")
  end)

  H.it("prints the version", function()
    local out, code = Helpers.cliText("version")
    H.eq(code, 0)
    H.contains(out, "arch-lua ")
  end)

  H.it("--out writes the plan to a file", function()
    local tmp = os.tmpname()
    local out, code = Helpers.cli("plan --json --out " .. tmp)
    H.eq(code, 0)
    local f = assert(io.open(tmp, "r"))
    local content = f:read("a")
    f:close()
    os.remove(tmp)
    H.ok(#content > 10, "file should not be empty")
    H.eq(Json.decode(content).host, "desktop")
  end)

  H.it("works from a subdirectory of the repo", function()
    local out, code = Helpers.cli("plan --json", (os.getenv("PWD") or ".") .. "/modules")
    H.eq(code, 0)
    H.eq(Json.decode(out).host, "desktop")
  end)
end)
