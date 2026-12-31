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
    H.ok(not keybinds:match("[\r\n]%-%-"), "no Lua comments leaked into KDL")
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
