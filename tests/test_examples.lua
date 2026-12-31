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
