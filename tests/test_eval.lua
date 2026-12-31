local H = require("harness")
local Helpers = require("helpers")

local function repo(hostBody, extra)
  return Helpers.repo("return {\n" .. hostBody .. "\n}\n", extra)
end

-- A reusable option surface for the fixtures.
local SCALARS = [==[
  options = {
    a = {
      x = { type = types.str, default = "def" },
      n = { type = types.int, default = 1 },
      flag = { type = types.bool, default = false },
      list = { type = types.listOf(types.str), default = {} },
      attrs = { type = types.attrs, default = {} },
    },
    files = { type = types.attrsOf(types.attrs), default = {} },
  },
]==]

H.describe("eval/defaults", function()
  H.it("uses the declared default when nothing defines the option", function()
    local r = Helpers.eval(repo(SCALARS .. [[
      config = { },
    ]]))
    H.eq(r.config.a.x, "def")
    H.eq(r.config.a.n, 1)
    H.eq(r.config.a.flag, false)
    H.ok(r.provenance["a.x"].usedDefault, "provenance should say default was used")
  end)

  H.it("materialises groups and leaves even when unset", function()
    local r = Helpers.eval(repo(SCALARS .. [[
      config = { },
    ]]))
    H.eq(r.config.files, {})
    H.eq(r.config.a.list, {})
  end)

  H.it("errors when an option without a default is never defined", function()
    Helpers.evalErr(repo([[
      options = { a = { x = types.str } },
      config = {},
    ]]), "option 'a.x' is used but never defined")
  end)
end)

H.describe("eval/merging", function()
  H.it("lists concatenate across modules", function()
    local r = Helpers.eval(repo([[
      imports = { "m/one.lua", "m/two.lua" },
    ]], {
      ["m/one.lua"] = "return { " .. SCALARS .. ' config = { a = { list = { "one" } } } }',
      ["m/two.lua"] = "return { " .. SCALARS .. ' config = { a = { list = { "two" } } } }',
    }))
    H.eq(r.config.a.list, { "one", "two" })
  end)

  H.it("attrsets merge per key", function()
    local r = Helpers.eval(repo([[
      imports = { "m/one.lua", "m/two.lua" },
    ]], {
      ["m/one.lua"] = 'return { ' .. SCALARS .. ' config = { files = { ["/etc/x"] = { text = "x" } } } }',
      ["m/two.lua"] = 'return { config = { files = { ["/etc/x"] = { mode = "0600" } } } }',
    }))
    H.eq(r.config.files["/etc/x"], { text = "x", mode = "0600" })
  end)

  H.it("mkForce replaces instead of merging", function()
    local r = Helpers.eval(repo([[
      imports = { "m/one.lua", "m/two.lua" },
    ]], {
      ["m/one.lua"] = 'return { config = { a = { list = { "from-one" } } }, ' .. SCALARS .. " }",
      ["m/two.lua"] = 'return { config = { a = { list = lib.mkForce({ "from-two" }) } } }',
    }))
    H.eq(r.config.a.list, { "from-two" })
  end)

  H.it("mkDefault yields to a plain definition", function()
    local r = Helpers.eval(repo([[
      imports = { "m/one.lua", "m/two.lua" },
    ]], {
      ["m/one.lua"] = "return { " .. SCALARS .. ' config = { a = { x = lib.mkDefault("defaulted") } } }',
      ["m/two.lua"] = 'return { config = { a = { x = "plain" } } }',
    }))
    H.eq(r.config.a.x, "plain")
  end)

  H.it("mkBefore and mkAfter order a list", function()
    local r = Helpers.eval(repo([[
      options = { a = { list = { type = types.listOf(types.str), default = {} } } },
      config = {
        a = { list = { "normal" } },
      },
    ]], {
      ["m/before.lua"] = 'return { config = { a = { list = lib.mkBefore({ "before" }) } } }',
      ["m/after.lua"] = 'return { config = { a = { list = lib.mkAfter({ "after" }) } } }',
    }))
    -- imported modules only run if the host imports them
    H.eq(r.config.a.list, { "normal" })
  end)

  H.it("honours mkBefore/mkAfter when imported", function()
    local r = Helpers.eval(repo([[
      imports = { "m/before.lua", "m/after.lua" },
      options = { a = { list = { type = types.listOf(types.str), default = {} } } },
      config = { a = { list = { "normal" } } },
    ]], {
      ["m/before.lua"] = 'return { config = { a = { list = lib.mkBefore({ "before" }) } } }',
      ["m/after.lua"] = 'return { config = { a = { list = lib.mkAfter({ "after" }) } } }',
    }))
    H.eq(r.config.a.list, { "before", "normal", "after" })
  end)

  H.it("mkMerge mixes conditional and unconditional definitions", function()
    local r = Helpers.eval(repo(SCALARS .. [[
      config = {
        a = {
          list = lib.mkMerge({
            { "always" },
            lib.mkIf(true, { "yes" }),
            lib.mkIf(false, { "no" }),
          }),
        },
      },
    ]]))
    H.eq(r.config.a.list, { "always", "yes" })
  end)

  H.it("reports a conflict with both origins", function()
    local err = Helpers.evalErr(repo([[
      imports = { "m/one.lua", "m/two.lua" },
    ]], {
      ["m/one.lua"] = "return { " .. SCALARS .. ' config = { a = { x = "one" } } }',
      ["m/two.lua"] = 'return { config = { a = { x = "two" } } }',
    }), "conflicting definitions for option 'a.x'")
    H.contains(err, "m/one.lua")
    H.contains(err, "m/two.lua")
  end)
end)

H.describe("eval/conditions", function()
  H.it("mkIf with a plain boolean", function()
    local r = Helpers.eval(repo(SCALARS .. [[
      config = { a = { x = lib.mkIf(true, "on"), n = lib.mkIf(false, 9) } },
    ]]))
    H.eq(r.config.a.x, "on")
    H.eq(r.config.a.n, 1)
  end)

  H.it("mkIf with a function reading another option", function()
    local r = Helpers.eval(repo(SCALARS .. [[
      config = {
        a = {
          flag = true,
          x = lib.mkIf(function(cfg) return cfg.a.flag end, "enabled"),
          n = lib.mkIf(function(cfg) return not cfg.a.flag end, 99),
        },
      },
    ]]))
    H.eq(r.config.a.x, "enabled")
    H.eq(r.config.a.n, 1)
  end)

  H.it("mkIf with an option path string", function()
    local r = Helpers.eval(repo(SCALARS .. [[
      config = {
        a = {
          flag = true,
          x = lib.mkIf("a.flag", "via-path"),
        },
      },
    ]]))
    H.eq(r.config.a.x, "via-path")
  end)

  H.it("nested mkIf requires every condition", function()
    local r = Helpers.eval(repo(SCALARS .. [[
      config = {
        a = {
          flag = true,
          n = 2,
          x = lib.mkIf(function(cfg) return cfg.a.flag end,
                lib.mkIf(function(cfg) return cfg.a.n == 2 end, "both")),
        },
      },
    ]]))
    H.eq(r.config.a.x, "both")
  end)

  H.it("a non-boolean condition is an error naming the site", function()
    local err = Helpers.evalErr(repo(SCALARS .. [[
      config = { a = { x = lib.mkIf(function() return "yes" end, "v") } },
    ]]), "instead of a bool")
    H.contains(err, "hosts/t.lua:")
  end)

  H.it("mkIf inside an attrset value drops the key when false", function()
    local r = Helpers.eval(repo(SCALARS .. [[
      config = {
        files = {
          ["/etc/on"] = lib.mkIf(true, { text = "on" }),
          ["/etc/off"] = lib.mkIf(false, { text = "off" }),
        },
      },
    ]]))
    H.eq(r.config.files["/etc/on"].text, "on")
    H.eq(r.config.files["/etc/off"], nil)
  end)

  H.it("mkIf inside a list drops the element when false", function()
    local r = Helpers.eval(repo(SCALARS .. [[
      config = {
        a = { list = { "a", lib.mkIf(false, "b"), "c" } },
      },
    ]]))
    H.eq(r.config.a.list, { "a", "c" })
  end)
end)

H.describe("eval/thunks", function()
  H.it("renders a file template from other options", function()
    local r = Helpers.eval(repo(SCALARS .. [[
      config = {
        a = { x = "terminal-value" },
        files = {
          ["/etc/x"] = { text = function(cfg) return "x=" .. cfg.a.x end },
        },
      },
    ]]))
    H.eq(r.config.files["/etc/x"].text, "x=terminal-value")
  end)

  H.it("a function may stand in for a whole option value", function()
    local r = Helpers.eval(repo(SCALARS .. [[
      config = {
        a = { list = function(cfg) return { cfg.a.x } end },
      },
    ]]))
    H.eq(r.config.a.list, { "def" })
  end)

  H.it("detects a thunk cycle instead of hanging", function()
    local err = Helpers.evalErr(repo(SCALARS .. [[
      config = {
        a = { x = function(cfg) return cfg.a.x .. "!" end },
      },
    ]]), "infinite recursion")
    H.contains(err, "a.x")
  end)

  H.it("reading config while a module loads is a helpful error", function()
    Helpers.evalErr(repo([[
      options = { a = { x = { type = types.str, default = "d" } } },
      config = {},
      description = tostring(config.a.x),
    ]]), "cannot read `config.a`")
  end)
end)

H.describe("eval/errors", function()
  H.it("unknown option names the site and lists siblings", function()
    local err = Helpers.evalErr(repo(SCALARS .. [[
      config = { a = { x = "ok", y = 1 } },
    ]]), "option 'a.y' does not exist")
    H.contains(err, "hosts/t.lua")
    H.contains(err, "options under 'a': attrs, flag, list, n, x")
  end)

  H.it("assigning a value to a group is rejected", function()
    Helpers.evalErr(repo(SCALARS .. [[
      config = { a = 5 },
    ]]), "is a group of options")
  end)

  H.it("a type error carries the origin", function()
    local err = Helpers.evalErr(repo([[
      options = { a = { port = { type = types.port, default = 1 } } },
      config = { a = { port = 70000 } },
    ]]), "invalid definition")
    H.contains(err, "hosts/t.lua")
  end)

  H.it("unknown top-level module keys are rejected", function()
    Helpers.evalErr(repo('  confg = {},\n'), "unknown top-level key 'confg'")
  end)

  H.it("a module must return a table", function()
    Helpers.evalErr({
      ["flake-or-init.lua"] = 'return { default = "t", hosts = { t = "hosts/t.lua" } }',
      ["hosts/t.lua"] = "return 5",
    }, "must return a table, got number")
  end)

  H.it("an unknown host lists what is available", function()
    Helpers.evalErr(Helpers.repo("return { config = {} }"), "known hosts: t", { host = "nope" })
  end)

  H.it("a missing import lists the paths it tried", function()
    Helpers.evalErr(repo([[ imports = { "m/nope" } ]]), "cannot resolve import 'm/nope'")
  end)
end)

H.describe("eval/modules", function()
  H.it("imports resolve relative to the importing file", function()
    local r = Helpers.eval({
      ["flake-or-init.lua"] = 'return { default = "t", hosts = { t = "hosts/t.lua" } }',
      ["hosts/t.lua"] = 'return { imports = { "sibling.lua" } }',
      ["hosts/sibling.lua"] = 'return { config = { a = { x = "from-sibling" } }, ' .. SCALARS .. " }",
    })
    H.eq(r.config.a.x, "from-sibling")
  end)

  H.it("imports are deduplicated and ordered depth-first", function()
    local r = Helpers.eval(repo([[ imports = { "m/one.lua", "m/two.lua" } ]], {
      ["m/one.lua"] = 'return { imports = { "three.lua" }, config = {} }',
      ["m/two.lua"] = 'return { imports = { "three.lua" }, config = {} }',
      ["m/three.lua"] = "return { config = {} }",
    }))
    local names = {}
    for _, m in ipairs(r.modules) do names[#names + 1] = m.rel:match("[^/]+$") end
    H.eq(names, { "three.lua", "one.lua", "two.lua", "t.lua" })
  end)

  H.it("import cycles are reported", function()
    local err = Helpers.evalErr(repo([[ imports = { "m/a.lua" } ]], {
      ["m/a.lua"] = 'return { imports = { "b.lua" } }',
      ["m/b.lua"] = 'return { imports = { "a.lua" } }',
    }), "import cycle")
    H.contains(err, "a.lua")
  end)
end)

H.describe("eval/assertions", function()
  H.it("collects every failed assertion instead of stopping at the first", function()
    local r = Helpers.eval(repo([[
      options = { a = { flag = { type = types.bool, default = false } } },
      config = {},
      assertions = {
        { assertion = function(cfg) return cfg.a.flag end, message = "flag must be on" },
        { assertion = false, message = "always fails" },
        { assertion = true, message = "never fails" },
      },
    ]]))
    H.eq(#r.assertions, 2)
    H.eq(r.assertions[1].message, "flag must be on")
    H.eq(r.assertions[2].message, "always fails")
  end)

  H.it("collects warnings separately", function()
    local r = Helpers.eval(repo([[
      options = {},
      config = {},
      warnings = { { assertion = false, message = "mind the gap" } },
    ]]))
    H.eq(#r.warnings, 1)
    H.eq(r.warnings[1].message, "mind the gap")
    H.eq(#r.assertions, 0)
  end)

  H.it("the failure names the module", function()
    local r = Helpers.eval(repo([[
      options = {},
      config = {},
      assertions = { { assertion = false, message = "nope" } },
    ]]))
    H.eq(r.assertions[1].origin, "hosts/t.lua")
  end)
end)
