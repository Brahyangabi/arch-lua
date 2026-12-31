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

    local keybinds = texts["/home/brahyan/.config/niri/keybinds.kdl"]
    H.ok(keybinds ~= nil, "keybinds.kdl is managed")
    H.contains(keybinds, 'Mod+Return { spawn "kitty"; }')
    H.contains(keybinds, 'Mod+B { spawn "helium"; }')
    H.contains(keybinds, 'Mod+Shift+B { spawn "zen-browser"; }')

    -- KDL has no "--" comments: a Lua comment leaking into a rendered file is
    -- a syntax error in the user's compositor config, not a cosmetic bug
    for path, text in pairs(texts) do
      if path:match("%.kdl$") then
        H.ok(not text:match("[\r\n]%-%-"), path .. " has a Lua comment")
      end
    end
  end)

  H.it("renders this machine's display and wallpaper", function()
    local built = evaluate()
    local byPath = {}
    for _, file in ipairs(built.manifest.files) do byPath[file.path] = file.text end

    local display = byPath["/home/brahyan/.config/niri/display.kdl"]
    H.contains(display, 'output "eDP-1" {')
    H.contains(display, 'mode "1920x1080@060.049"')
    H.contains(display, "scale 1.2")

    local autostart = byPath["/home/brahyan/.config/niri/autostart.kdl"]
    H.contains(autostart, "find /home/brahyan/Wall -maxdepth 1 -type f | shuf -n 1")
    H.contains(autostart, 'spawn-at-startup "waybar"')
  end)

  H.it("a fixed wallpaper replaces the random one", function()
    local Eval = require("lib.eval")
    local original = io.open(ROOT .. "/hosts/cachyos.lua", "r")
    local source = original:read("a")
    original:close()

    local tmp = os.tmpname() .. "-wall"
    os.execute("cp -r " .. ("'" .. ROOT .. "'") .. " " .. ("'" .. tmp .. "'"))
    local patched = source:gsub('wallpaperDir = "/home/brahyan/Wall";',
      'wallpaper = "/home/brahyan/Wall/one.png";')
    H.ok(source ~= patched, "the test patched the host file")
    local f = assert(io.open(tmp .. "/hosts/cachyos.lua", "w"))
    f:write(patched)
    f:close()

    local result = Eval.evaluate({ root = tmp, entry = "flake-or-init.lua", host = "cachyos" })
    local Plan = require("lib.plan")
    local built = Plan.build(result.config, { host = result.host })
    local text
    for _, file in ipairs(built.manifest.files) do
      if file.path:match("autostart%.kdl$") then text = file.text end
    end
    H.contains(text, '"-i" "/home/brahyan/Wall/one.png"')
    H.ok(not text:find("shuf", 1, true), "no random pick when a file is given")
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
