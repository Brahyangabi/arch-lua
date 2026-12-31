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

local function host(body)
  return Helpers.repo("return {\n" .. BASE .. (body or "") .. "\n}\n")
end

H.describe("plan/manifest", function()
  H.it("has the documented shape", function()
    local built = Helpers.plan(host([[
      config = {
        archLua = { hostName = "desktop", packages = { "git" } },
        files = { ["/etc/x"] = { text = "hello" } },
      },
    ]]))
    local m = built.manifest
    H.eq(m.schema, 2)
    H.eq(m.host, "desktop")
    H.eq(m.packages.explicit, { "git" })
    H.eq(#m.files, 1)
    H.eq(m.files[1].path, "/etc/x")
    H.eq(m.files[1].mode, "0644")
    H.eq(m.files[1].owner, "root")
    H.eq(m.files[1].group, "root")
    H.eq(#built.hash, 64)
  end)

  H.it("sorts and deduplicates packages", function()
    local built = Helpers.plan(host([[
      config = { archLua = { hostName = "h", packages = { "zsh", "git", "zsh" } } },
    ]]))
    H.eq(built.manifest.packages.explicit, { "git", "zsh" })
  end)

  H.it("sorts files by path", function()
    local built = Helpers.plan(host([[
      config = {
        archLua = { hostName = "h" },
        files = {
          ["/etc/zzz"] = { text = "z" },
          ["/etc/aaa"] = { text = "a" },
        },
      },
    ]]))
    H.eq(built.manifest.files[1].path, "/etc/aaa")
    H.eq(built.manifest.files[2].path, "/etc/zzz")
  end)

  H.it("normalises the trailing newline and counts the real bytes", function()
    local built = Helpers.plan(host([[
      config = {
        archLua = { hostName = "h" },
        files = { ["/etc/x"] = { text = "abc" } },
      },
    ]]))
    H.eq(built.manifest.files[1].text, "abc\n")
    H.eq(built.manifest.files[1].bytes, 4)
  end)

  H.it("pads a three digit mode", function()
    local built = Helpers.plan(host([[
      config = {
        archLua = { hostName = "h" },
        files = { ["/etc/s"] = { text = "x", mode = "600" } },
      },
    ]]))
    H.eq(built.manifest.files[1].mode, "0600")
  end)

  H.it("is byte-stable for the same config and changes when content changes", function()
    local files = host([[
      config = {
        archLua = { hostName = "h", packages = { "git" } },
        files = { ["/etc/x"] = { text = "one" } },
      },
    ]])
    local a = Helpers.plan(files)
    local b = Helpers.plan(files)
    H.eq(a.hash, b.hash)
    H.eq(Json.encode(a.manifest), Json.encode(b.manifest))

    local changed = host([[
      config = {
        archLua = { hostName = "h", packages = { "git" } },
        files = { ["/etc/x"] = { text = "two" } },
      },
    ]])
    H.ok(a.hash ~= Helpers.plan(changed).hash, "hash should change with content")
  end)

  H.it("records prune and empty lists as JSON arrays", function()
    local built = Helpers.plan(host([[
      config = { archLua = { hostName = "h", prune = true } },
    ]]))
    H.eq(built.manifest.packages.prune, true)
    local encoded = Json.encode(built.manifest.packages)
    H.contains(encoded, '"aur":[]')
    H.contains(encoded, '"explicit":[]')
  end)

  H.it("carries users, groups and units through", function()
    local built = Helpers.plan(host([[
      config = {
        archLua = { hostName = "h" },
        users = {
          users = { brahyan = { groups = { "wheel" } } },
          groups = { wheel = {} },
        },
        systemd = {
          services = { ["fstrim.timer"] = { enable = true } },
          user = { services = { swaybg = { enable = true } } },
        },
      },
    ]]))
    H.ok(built.manifest.users.users.brahyan ~= nil)
    H.ok(built.manifest.users.groups.wheel ~= nil)
    H.eq(built.manifest.systemd.services["fstrim.timer"].enable, true)
    H.eq(built.manifest.systemd.userServices.swaybg.enable, true)
  end)
end)

H.describe("plan/validation", function()
  local function expectFail(body, needle)
    local err = H.raises(function() Helpers.plan(host(body)) end, needle)
    return err
  end

  H.it("requires hostName", function()
    expectFail("config = {}", "archLua.hostName")
  end)

  H.it("warns when hostName disagrees with the selected host", function()
    local files = host('config = { archLua = { hostName = "other" } }')
    local built = Helpers.plan(files, { host = "t" })
    H.eq(built.manifest.host, "other")
    H.eq(#built.warnings, 1)
    H.contains(built.warnings[1], "usually match")
  end)

  H.it("rejects a relative file path", function()
    expectFail([[config = { archLua = { hostName = "h" }, files = { ["etc/x"] = { text = "x" } } }]],
      "must be an absolute path")
  end)

  H.it("rejects path traversal in a file path", function()
    expectFail([[config = { archLua = { hostName = "h" }, files = { ["/etc/../x"] = { text = "x" } } }]],
      "must not contain '..'")
  end)

  H.it("rejects a bad mode", function()
    expectFail([[config = { archLua = { hostName = "h" }, files = { ["/etc/x"] = { text = "x", mode = "u+rw" } } }]],
      "must be an octal string")
  end)

  H.it("rejects an unknown file key", function()
    expectFail([[config = { archLua = { hostName = "h" }, files = { ["/etc/x"] = { text = "x", executable = true } } }]],
      "unknown key 'executable'")
  end)

  H.it("requires text (templates only, this milestone)", function()
    expectFail([[config = { archLua = { hostName = "h" }, files = { ["/etc/x"] = { mode = "0644" } } }]],
      "`text` is required")
  end)

  H.it("rejects a package listed both as repo and AUR", function()
    expectFail([[
      config = { archLua = {
        hostName = "h",
        packages = { "yay" },
        aurPackages = { "yay" },
      } },
    ]], "listed in both")
  end)

  H.it("rejects AUR packages when allowAur is false", function()
    expectFail([[
      config = { archLua = {
        hostName = "h",
        allowAur = false,
        aurPackages = { "something-bin" },
      } },
    ]], "archLua.allowAur is false")
  end)
end)

H.describe("plan/render", function()
  H.it("mentions the host, the files and the fact nothing happened", function()
    local built = Helpers.plan(host([[
      config = {
        archLua = { hostName = "desktop", packages = { "git" } },
        files = { ["/etc/x"] = { text = "hello" } },
      },
    ]]))
    local Plan = require("lib.plan")
    local text = Plan.render(built)
    H.contains(text, "host desktop")
    H.contains(text, "/etc/x")
    H.contains(text, "dry run")
    H.contains(text, built.hash)
  end)
end)
