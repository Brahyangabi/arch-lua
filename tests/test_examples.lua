-- The example profile is documentation that must keep working.
--
-- It is the only place where all ten templates, eleven modules and the option
-- surface are exercised together, so a change that breaks it breaks a user's
-- starting point.

local H = require("harness")

local ROOT = H.REPO .. "/examples/cachyos-niri"

local function evaluate()
  local Eval = require("lib.eval")
  local result = Eval.evaluate({ root = ROOT, entry = "flake-or-init.lua", host = "cachyos" })
  local Plan = require("lib.plan")
  return Plan.build(result.config, { host = result.host }), result
end

H.describe("examples/import-packages", function()
  local Helpers = require("helpers")

  --- Copy the example to a temp dir and give it fake pacman state.
  local function copy(extra)
    local tmp = os.tmpname() .. "-import"
    os.execute("cp -r " .. ("'" .. ROOT .. "'") .. " " .. ("'" .. tmp .. "'"))
    os.execute("rm -rf " .. ("'" .. tmp .. "/.git'"))
    local tools = Helpers.fakeTools(tmp)
    local f = assert(io.open(tools.stateDir .. "/explicit", "w"))
    f:write("firefox\nnoctalia\nniri\n")
    f:close()
    local g = assert(io.open(tools.stateDir .. "/foreign", "w"))
    g:write("sklauncher-bin\n")
    g:close()
    for name, content in pairs(extra or {}) do
      local h = assert(io.open(tmp .. "/" .. name, "w"))
      h:write(content)
      h:close()
    end
    return tmp, tools
  end

  H.it("does not repeat packages the modules already declare", function()
    local tmp, tools = copy()
    local out, code = Helpers.cliText("import-packages --force", tmp,
      { ARCH_LUA_PACMAN = tools.toolPath .. "/pacman" })
    H.eq(code, 0)
    H.contains(out, "already declared by a module")

    local f = assert(io.open(tmp .. "/modules/packages.lua", "r"))
    local text = f:read("a")
    f:close()
    H.contains(text, '"firefox"')
    H.ok(not text:find('"noctalia"', 1, true), "noctalia belongs to modules/niri.lua")
    H.ok(not text:find('"niri"', 1, true), "niri belongs to modules/niri.lua")
    H.ok(not text:find('"sklauncher-bin"', 1, true), "declared AUR package skipped")

    -- and the result still evaluates
    local _, checkCode = Helpers.cli("check", tmp)
    H.eq(checkCode, 0)
    os.execute("rm -rf " .. ("'" .. tmp .. "'"))
  end)

  H.it("explains a package declared in both lists", function()
    local tmp, tools = copy({
      ["modules/packages.lua"] = [[
return {
  config = {
    archLua = {
      packages = {},
      aurPackages = { "noctalia" },
    },
  },
}
]],
    })
    local out, code = Helpers.cliText("check", tmp,
      { ARCH_LUA_PACMAN = tools.toolPath .. "/pacman" })
    H.eq(code, 1)
    H.contains(out, "listed in both archLua.packages and archLua.aurPackages")
    H.contains(out, "keep exactly one declaration")
    H.contains(out, "chaotic-aur")

    -- the fix is one command, and it must work even though the profile is broken
    local fixOut, fixCode = Helpers.cliText("import-packages --force", tmp,
      { ARCH_LUA_PACMAN = tools.toolPath .. "/pacman" })
    H.eq(fixCode, 0)
    H.contains(fixOut, "does not build yet")
    local _, afterCode = Helpers.cli("check", tmp, { ARCH_LUA_PACMAN = tools.toolPath .. "/pacman" })
    H.eq(afterCode, 0)
    os.execute("rm -rf " .. ("'" .. tmp .. "'"))
  end)
end)

H.describe("examples/cachyos-niri", function()
  H.it("evaluates with no assertion failures", function()
    local built, result = evaluate()
    H.eq(result.host, "cachyos")
    H.eq(#(result.assertions or {}), 0, "assertions")
    H.ok(built.manifest ~= nil, "a manifest was produced")
  end)

  H.it("declares the niri session and its packages", function()
    local built = evaluate()
    local packages = {}
    for _, pkg in ipairs(built.manifest.packages.explicit) do packages[pkg] = true end
    H.ok(packages["niri"], "niri is declared")
    H.ok(packages["kitty"], "the terminal is declared")
    H.ok(packages["pipewire"], "audio is declared")
    H.ok(packages["steam"], "gaming is declared")
    H.ok(not packages["nginx"], "the web stack stays off by default")
    -- noctalia is an [extra] package, not an AUR build
    H.ok(packages["noctalia"], "the shell is a repo package")
  end)

  H.it("puts in aurPackages only what a repo does not already build", function()
    local built = evaluate()
    local aur = {}
    for _, pkg in ipairs(built.manifest.packages.aur) do aur[pkg] = true end

    -- chaotic-aur builds these, and modules/repos.lua declares it
    for _, pkg in ipairs({ "qimgv-git", "zen-browser-bin", "helium-browser-bin" }) do
      H.ok(not aur[pkg], pkg .. " is a chaotic-aur package, not a build")
    end
    -- these are on neither Arch nor chaotic-aur
    H.ok(aur["sklauncher-bin"], "sklauncher is a real AUR build")
    H.ok(aur["equicord"], "equicord is a real AUR build")
  end)

  H.it("renders every managed file, including all ten KDL files", function()
    local built = evaluate()
    local kdl, texts = 0, {}
    for _, file in ipairs(built.manifest.files) do
      H.ok(type(file.text) == "string" and #file.text > 0, file.path .. " has content")
      texts[file.path] = file.text
      if file.path:match("%.kdl$") then kdl = kdl + 1 end
    end
    H.eq(kdl, 10, "nine includes plus config.kdl")

    -- braces must balance: a template typo produces an unparsable .kdl
    for path, text in pairs(texts) do
      if path:match("%.kdl$") then
        local opens = select(2, text:gsub("{", ""))
        local closes = select(2, text:gsub("}", ""))
        H.eq(opens, closes, path .. " has unbalanced braces")
      end
    end

    local keybinds = texts["/home/brahyan/.config/niri/cfg/keybinds.kdl"]
    H.ok(keybinds ~= nil, "keybinds.kdl is managed")
    H.contains(keybinds, 'spawn "kitty"; }')
    H.contains(keybinds, '"noctalia" "msg" "volume-up"')
    H.contains(keybinds, '"/home/brahyan/.scripts/wofi/cliphist"')
    H.contains(keybinds, 'spawn-sh "noctalia msg power-cycle"')

    -- a key bound twice is a config niri accepts and a user never notices
    local seen, dupes = {}, {}
    for key in keybinds:gmatch("[\r\n]%s*([%w+]+)%s+[^%s]") do
      if key:match("^%u") or key:match("^Mod") or key:match("^CTRL") then
        if seen[key] then dupes[#dupes + 1] = key end
        seen[key] = true
      end
    end
    H.eq(#dupes, 0, "duplicate keybinds: " .. table.concat(dupes, ", "))

    -- KDL has no "--" comments: a Lua comment leaking into a rendered file is
    -- a syntax error in the user's compositor config, not a cosmetic bug
    for path, text in pairs(texts) do
      if path:match("%.kdl$") then
        H.ok(not text:match("[\r\n]%-%-"), path .. " has a Lua comment")
      end
    end
  end)

  H.it("renders this machine's display, shell and theme", function()
    local built = evaluate()
    local byPath = {}
    for _, file in ipairs(built.manifest.files) do byPath[file.path] = file.text end

    local display = byPath["/home/brahyan/.config/niri/cfg/display.kdl"]
    H.contains(display, 'output "eDP-1" {')
    H.contains(display, 'mode "1920x1080@060.049"')
    H.contains(display, "scale 1.2")

    local autostart = byPath["/home/brahyan/.config/niri/cfg/autostart.kdl"]
    H.contains(autostart, 'spawn-sh-at-startup "noctalia --daemon"')
    H.contains(autostart, 'spawn-at-startup "waybar"')
    H.contains(autostart, 'spawn-at-startup "wl-paste" "--type" "text"')
    H.contains(autostart, 'spawn-at-startup "/home/brahyan/.scripts/niri/niri_tilemod.py"')

    local theme = byPath["/home/brahyan/.config/niri/cfg/theme.kdl"]
    H.contains(theme, 'xcursor-theme "catppuccin-mocha-dark-cursors"')
    H.contains(theme, 'match namespace="^waybar$"')
    H.contains(theme, "blur true")

    local main = byPath["/home/brahyan/.config/niri/config.kdl"]
    H.ok(main ~= nil, "the entry file is config.kdl, not cfg/config.kdl")
    H.contains(main, 'include "cfg/keybinds.kdl"')
    H.ok(byPath["/home/brahyan/.config/niri/cfg/config.kdl"] == nil,
      "no config.kdl inside cfg/")
  end)

  H.it("turning noctalia off takes its keys and daemon with it", function()
    local Eval = require("lib.eval")
    local original = io.open(ROOT .. "/hosts/cachyos.lua", "r")
    local source = original:read("a")
    original:close()

    local tmp = os.tmpname() .. "-noctalia"
    os.execute("cp -r " .. ("'" .. ROOT .. "'") .. " " .. ("'" .. tmp .. "'"))
    local patched = source:gsub("noctalia = true;", "noctalia = false;")
    H.ok(source ~= patched, "the test patched the host file")
    local f = assert(io.open(tmp .. "/hosts/cachyos.lua", "w"))
    f:write(patched)
    f:close()

    local result = Eval.evaluate({ root = tmp, entry = "flake-or-init.lua", host = "cachyos" })
    local Plan = require("lib.plan")
    local built = Plan.build(result.config, { host = result.host })

    local byPath = {}
    for _, file in ipairs(built.manifest.files) do byPath[file.path] = file.text end
    local keybinds = byPath["/home/brahyan/.config/niri/cfg/keybinds.kdl"]
    local autostart = byPath["/home/brahyan/.config/niri/cfg/autostart.kdl"]

    H.ok(not keybinds:find("noctalia", 1, true), "no key spawns a shell that is off")
    H.contains(keybinds, '{ spawn "wpctl" "set-volume"')
    H.contains(keybinds, '{ spawn "playerctl" "play-pause"')
    H.ok(not autostart:find("noctalia --daemon", 1, true), "no daemon is started")
    H.contains(autostart, 'spawn-at-startup "waybar"')

    -- the fallback keys must not collide with the ones that stayed
    local seen, dupes = {}, {}
    for key in keybinds:gmatch("[\r\n]%s*([%w+]+)%s+[^%s]") do
      if key:match("^%u") or key:match("^Mod") or key:match("^CTRL") then
        if seen[key] then dupes[#dupes + 1] = key end
        seen[key] = true
      end
    end
    H.eq(#dupes, 0, "duplicate keybinds: " .. table.concat(dupes, ", "))
    local opens = select(2, keybinds:gsub("{", ""))
    local closes = select(2, keybinds:gsub("}", ""))
    H.eq(opens, closes, "balanced braces without noctalia")

    os.execute("rm -rf " .. ("'" .. tmp .. "'"))
  end)

  H.it("owns the niri files as the user, not as root", function()
    local built = evaluate()
    for _, file in ipairs(built.manifest.files) do
      if file.path:match("^/home/") then
        H.eq(file.owner, "brahyan")
        H.eq(file.group, "brahyan")
      end
    end
  end)

  H.it("turning a feature off removes its packages", function()
    local Eval = require("lib.eval")
    local original = io.open(ROOT .. "/hosts/cachyos.lua", "r")
    local source = original:read("a")
    original:close()

    local tmp = os.tmpname() .. "-cfg"
    os.execute("cp -r " .. ("'" .. ROOT .. "'") .. " " .. ("'" .. tmp .. "'"))
    local patched = source:gsub("gaming = { enable = true }", "gaming = { enable = false }")
    local f = assert(io.open(tmp .. "/hosts/cachyos.lua", "w"))
    f:write(patched)
    f:close()

    local result = Eval.evaluate({ root = tmp, entry = "flake-or-init.lua", host = "cachyos" })
    local Plan = require("lib.plan")
    local built = Plan.build(result.config, { host = result.host })
    local packages = {}
    for _, pkg in ipairs(built.manifest.packages.explicit) do packages[pkg] = true end
    H.ok(not packages["steam"], "steam is gone")
    H.ok(packages["niri"], "niri survives")

    os.execute("rm -rf " .. ("'" .. tmp .. "'"))
  end)
end)

-- The flakes example -------------------------------------------------------
--
-- Two directories, one of them an input. The lock pins the input's bytes, so
-- this test is also the thing that notices when someone edits
-- examples/flakes/shared without re-running `arch-lua lock`.

local FlakeROOT = H.REPO .. "/examples/flakes"

H.describe("examples/flakes", function()
  local Helpers = require("helpers")
  local Lock = require("lib.lock")
  local Json = require("lib.json")

  --- A copy of the example, so a fetch writes into a temp cache and the
  --- committed lock can be compared with what the copy produces.
  local function copy(fn)
    local tmp = os.tmpname() .. "-flakes"
    os.execute("cp -r " .. ("'" .. FlakeROOT .. "'") .. " " .. ("'" .. tmp .. "'"))
    local ok, err = pcall(fn, tmp)
    os.execute("rm -rf " .. ("'" .. tmp .. "'"))
    if not ok then error(err, 0) end
  end

  H.it("its lock matches the inputs it declares", function()
    local entry = require("lib.modules").loadEntry(FlakeROOT .. "/cfg", "flake-or-init.lua")
    local status = Lock.check(FlakeROOT .. "/cfg", entry.inputs)
    H.eq(status.status, "ok", Lock.describe(status))
    H.eq(status.unfetched, {}, "the example ships with its input fetched")
  end)

  H.it("plans the modules that live in the input", function()
    copy(function(tmp)
      local root = tmp .. "/cfg"
      local fakeRoot = tmp .. "/root"
      os.execute("mkdir -p " .. ("'" .. fakeRoot .. "'"))
      local out, code, err = Helpers.cli(
        "plan --repo " .. root .. " --root-dir " .. fakeRoot .. " --json", root,
        { ARCH_LUA_INPUTS_DIR = tmp .. "/cache" })
      H.eq(code, 0, err)
      local m = Json.decode(out)

      local pkgs = {}
      for _, p in ipairs(m.packages.explicit) do pkgs[p] = true end
      H.ok(pkgs["pipewire"], "the audio module came through")
      H.ok(pkgs["ripgrep"], "the dev module came through")
      H.ok(pkgs["zsh"], "the host's own packages came through")

      H.ok(m.files["/etc/pipewire/pipewire.conf.d/10-quantum.conf"] ~= nil
        or (function()
          for _, f in ipairs(m.files) do
            if f.path == "/etc/pipewire/pipewire.conf.d/10-quantum.conf" then return true end
          end
          return false
        end)(), "the input rendered a file")

      local enabled = {}
      for _, s in ipairs(m.services.enabled) do enabled[s] = true end
      H.ok(enabled["pipewire"], "the input turned a service on")
      H.ok(enabled["bluetooth"], "and honours the option that does it")
      H.ok(m.inputs and m.inputs.shared and m.inputs.shared.sha256:match("^sha256:%x+$") ~= nil,
        "the manifest records the pin")
    end)
  end)

  H.it("--override-input swaps the input for one run", function()
    copy(function(tmp)
      local root = tmp .. "/cfg"
      os.execute("mkdir -p " .. ("'" .. tmp .. "/root'"))

      -- a working copy of the input, with one extra package in it
      os.execute("cp -r " .. ("'" .. tmp .. "/shared'") .. " " .. ("'" .. tmp .. "/work'"))
      local f = assert(io.open(tmp .. "/work/modules/dev.lua", "r"))
      local text = f:read("a")
      f:close()
      text = text:gsub('"git", "neovim"', '"git", "neovim", "starship"')
      local g = assert(io.open(tmp .. "/work/modules/dev.lua", "w"))
      g:write(text)
      g:close()

      local function plan(args)
        local out, code, err = Helpers.cli(
          "plan --repo " .. root .. " --root-dir " .. tmp .. "/root --json" .. (args or ""),
          root, { ARCH_LUA_INPUTS_DIR = tmp .. "/cache" })
        return Json.decode(out), code, err
      end

      local pinned = plan()
      local withOverride, code, err = plan(" --override-input shared=path:" .. tmp .. "/work")
      H.eq(code, 0, err)
      H.contains(err, "input 'shared' overridden to path:" .. tmp .. "/work")

      local function has(m, name)
        for _, p in ipairs(m.packages.explicit) do
          if p == name then return true end
        end
        return false
      end
      H.ok(not has(pinned, "starship"), "the pin does not have it")
      H.ok(has(withOverride, "starship"), "the override does")
      H.ok(withOverride.sha256 or true)
      H.eq(withOverride.inputs.shared.rev, nil, "a copied directory has no revision")
      H.ok(withOverride.inputs.shared.sha256:match("^sha256:%x+$") ~= nil,
        "the override still reports what it pinned")
    end)
  end)
end)

-- The repository's own profile (hosts/desktop.lua at the root) is what
-- `arch-lua plan` runs from this checkout, and it is the file a new profile is
-- copied from. It has rotted once already: lib/ grew an option (archLua.repos,
-- then archLua.archiveDate) while this file still declared the older surface,
-- so a host setting it failed to evaluate. Declarations are the contract, and
-- nothing else checks them here.
H.describe("repository profile", function()
  local Helpers = require("helpers")

  H.it("declares every archLua option the code reads", function()
    local out, code, err = Helpers.cli("options", H.REPO)
    H.eq(code, 0, err)
    for _, key in ipairs({ "archLua.hostName", "archLua.packages", "archLua.aurPackages",
                           "archLua.prune", "archLua.keepPackages", "archLua.repos",
                           "archLua.archiveDate", "archLua.stateDir", "archLua.runDir",
                           "archLua.aurHelper", "archLua.generationLimit" }) do
      H.contains(out, key .. " ")
    end
    H.contains(out, "modules/base.lua")
  end)

  H.it("plans without being told which host", function()
    local out, code, err = Helpers.cli("plan", H.REPO)
    H.eq(code, 0, err)
    H.contains(out, "arch-lua plan -- host desktop")
    H.contains(out, "no (additive)")
  end)
end)
