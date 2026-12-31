local H = require("harness")
local Helpers = require("helpers")
local Scaffold = require("lib.scaffold")
local Lock = require("lib.lock")
local Eval = require("lib.eval")
local Plan = require("lib.plan")
local Json = require("lib.json")

local EXPECTED = {
  "flake-or-init.lua",
  "hosts/desktop.lua",
  "modules/base.lua",
  "modules/sway.lua",
  "modules/files/sway-config.lua",
  "secrets/README.md",
  "secrets/.gitignore",
  ".gitignore",
  "README.md",
}

-- A fake pacman, so --from-system is tested for real instead of skipped.
local FAKE_PACMAN = [[#!/bin/sh
case "$1" in
  -Qqen) printf 'base\nlinux\ngit\nneovim\nzsh\nnetworkmanager\n' ; exit 0 ;;
  -Qqem) printf 'yay-bin\n' ; exit 0 ;;
esac
exit 1
]]

local function writeFile(path, content)
  local f = assert(io.open(path, "w"))
  f:write(content)
  f:close()
end

H.describe("init/render", function()
  H.it("renders a complete profile", function()
    local files = Scaffold.render({ host = "desktop", packages = { "neovim" } })
    local seen = {}
    for _, f in ipairs(files) do
      seen[f.path] = true
      H.ok(f.content:sub(-1) == "\n", f.path .. " should end with a newline")
    end
    for _, path in ipairs(EXPECTED) do
      H.ok(seen[path], "expected " .. path)
    end
  end)

  H.it("every generated file is valid Lua", function()
    for _, f in ipairs(Scaffold.render({ host = "desktop" })) do
      if f.path:match("%.lua$") then
        local chunk, err = load(f.content, f.path)
        H.ok(chunk ~= nil, f.path .. " does not parse: " .. tostring(err))
      end
    end
  end)

  H.it("substitutes the host everywhere and nothing is left unexpanded", function()
    local files = Scaffold.render({ host = "workstation" })
    for _, f in ipairs(files) do
      H.ok(not f.content:find("@[A-Z_]+@"), f.path .. " has an unexpanded placeholder")
    end
    local byPath = {}
    for _, f in ipairs(files) do byPath[f.path] = f.content end
    H.contains(byPath["flake-or-init.lua"], 'default = "workstation"')
    H.contains(byPath["hosts/workstation.lua"], 'hostName = "workstation"')
  end)

  H.it("refuses an unusable host name", function()
    H.raises(function() Scaffold.render({ host = "not a host!" }) end, "not usable")
    H.raises(function() Scaffold.render({ host = "" }) end, "not usable")
  end)

  H.it("seeds packages without repeating what base already installs", function()
    local seeded = Scaffold.seedPackages({ "git", "base", "neovim", "zsh", "linux" })
    H.eq(seeded, { "neovim", "zsh" })
  end)
end)

H.describe("init/readInstalled", function()
  H.it("reads native and foreign packages from pacman", function()
    Helpers.withRepo({ ["pacman"] = FAKE_PACMAN }, function(root)
      os.execute("chmod +x '" .. root .. "/pacman'")
      local native, foreign, err = Scaffold.readInstalled(root .. "/pacman")
      H.eq(err, nil)
      H.eq(native, { "base", "git", "linux", "neovim", "networkmanager", "zsh" })
      H.eq(foreign, { "yay-bin" })
    end)
  end)

  H.it("degrades with a reason when pacman is unusable", function()
    local native, foreign, err = Scaffold.readInstalled("/nonexistent/pacman-binary")
    H.eq(native, nil)
    H.eq(foreign, nil)
    H.contains(err, "could not run")
  end)
end)

H.describe("init/write", function()
  H.it("creates the profile and is idempotent", function()
    Helpers.withRepo({}, function(root)
      local actions = Scaffold.write(root, { host = "desktop" })
      for _, a in ipairs(actions) do H.eq(a.action, "created") end

      local again = Scaffold.write(root, { host = "desktop" })
      for _, a in ipairs(again) do H.eq(a.action, "unchanged") end
    end)
  end)

  H.it("refuses to clobber a differing file unless forced", function()
    Helpers.withRepo({}, function(root)
      Scaffold.write(root, { host = "desktop" })
      writeFile(root .. "/modules/base.lua", "-- my edits\n")
      H.raises(function() Scaffold.write(root, { host = "desktop" }) end, "--force")
      local forced = Scaffold.write(root, { host = "desktop", force = true })
      local overwritten = 0
      for _, a in ipairs(forced) do
        if a.action == "overwritten" then overwritten = overwritten + 1 end
      end
      H.eq(overwritten, 1)
    end)
  end)
end)

H.describe("init/generated profile evaluates", function()
  local function generated(opts)
    local result
    Helpers.withRepo({}, function(root)
      Scaffold.write(root, opts)
      Lock.sync(root, {})
      result = Eval.evaluate({ root = root, host = opts.host or "desktop" })
      result._root = root
      result._plan = Plan.build(result.config, { host = result.host })
    end)
    return result
  end

  H.it("passes its own assertions", function()
    local r = generated({ host = "desktop" })
    H.eq(#r.assertions, 0)
    H.eq(#r.warnings, 0)
  end)

  H.it("plans sway by default", function()
    local r = generated({ host = "desktop" })
    H.eq(r._plan.manifest.host, "desktop")
    local paths = {}
    for _, f in ipairs(r._plan.manifest.files) do paths[f.path] = true end
    H.ok(paths["/etc/sway/config"], "sway config should be rendered")
    H.ok(paths["/etc/vconsole.conf"], "vconsole should be rendered")
    local hasSway = false
    for _, p in ipairs(r._plan.manifest.packages.explicit) do
      if p == "sway" then hasSway = true end
    end
    H.ok(hasSway, "sway should be in the package list")
  end)

  H.it("can be generated with sway disabled", function()
    local r = generated({ host = "desktop", sway = false })
    for _, f in ipairs(r._plan.manifest.files) do
      H.ok(f.path ~= "/etc/sway/config", "sway config should be absent")
    end
    for _, p in ipairs(r._plan.manifest.packages.explicit) do
      H.ok(p ~= "sway", "sway should not be requested")
    end
  end)

  H.it("keeps seeded packages and AUR entries", function()
    local r = generated({
      host = "desktop",
      packages = { "neovim", "zsh" },
      aurPackages = { "yay-bin" },
      user = "brahyan",
    })
    local m = r._plan.manifest
    H.eq(m.packages.aur, { "yay-bin" })
    local has = {}
    for _, p in ipairs(m.packages.explicit) do has[p] = true end
    H.ok(has.neovim and has.zsh, "seeded packages should survive")
    H.ok(m.users.users.brahyan ~= nil, "seeded user should be declared")
  end)
end)

H.describe("init/cli", function()
  H.it("creates a profile in an empty directory and plans it", function()
    Helpers.withRepo({}, function(root)
      local out, code = Helpers.cliText("init --no-sway", root)
      H.eq(code, 0)
      H.contains(out, "profile")
      H.contains(out, "flake-or-init.lua")

      local out2, code2 = Helpers.cli("plan --json", root)
      H.eq(code2, 0)
      local m = Json.decode(out2)
      H.ok(#m.files >= 1, "the generated profile should manage files")
    end)
  end)

  H.it("re-running init changes nothing", function()
    Helpers.withRepo({}, function(root)
      Helpers.cliText("init --host boxy", root)
      local out, code = Helpers.cliText("init --host boxy", root)
      H.eq(code, 0)
      H.contains(out, "unchanged")
    end)
  end)

  H.it("refuses to overwrite local edits without --force", function()
    Helpers.withRepo({}, function(root)
      Helpers.cliText("init --host desktop", root)
      writeFile(root .. "/hosts/desktop.lua", "-- mine now\n")
      local out, code = Helpers.cliText("init --host desktop", root)
      H.eq(code, 1)
      H.contains(out, "already exists")
      H.contains(out, "--force")

      local out2, code2 = Helpers.cliText("init --host desktop --force", root)
      H.eq(code2, 0)
      H.contains(out2, "overwritten")
    end)
  end)

  H.it("writes a lock so the first plan is warning-free", function()
    Helpers.withRepo({}, function(root)
      Helpers.cliText("init --no-sway", root)
      local out, code = Helpers.cliText("plan", root)
      H.eq(code, 0)
      H.ok(not out:find("warning", 1, true), "no warnings expected: " .. out)
      local f = assert(io.open(root .. "/" .. Lock.FILE, "r"))
      local lock = f:read("a")
      f:close()
      H.eq(Json.decode(lock).version, 1)
    end)
  end)

  H.it("reports when the system has no pacman to read", function()
    Helpers.withRepo({}, function(root)
      local out, code = Helpers.cliText("init --from-system --no-sway", root)
      -- The sandbox has no pacman: init must still succeed, with a note.
      H.eq(code, 0)
      H.contains(out, "profile")
      H.ok(out:find("note:", 1, true) ~= nil or os.getenv("ARCH_LUA_PACMAN") ~= nil,
        "expected a note about pacman: " .. out)
    end)
  end)
end)
