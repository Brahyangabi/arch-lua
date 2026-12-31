-- The services layer: one declaration that expands into packages, files, units
-- and accounts, expanded at plan time and then treated like anything else.
--
-- The two failure modes these tests exist for:
--   * a service quietly doing nothing (a typo, a disabled default)
--   * the layer taking `services.<name>` away from profiles that already use it

local H = require("harness")
local Helpers = require("helpers")
local Json = require("lib.json")

local OPTIONS = [==[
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
]==]

-- the profile's own `services.sway`: the escape hatch the bundled example and
-- every scaffolded profile already rely on
local SWAY = [==[
{ sway = { enable = { type = types.bool, default = false } } }
]==]

--- A profile that opts into the typed services tree.
local function typedProfile(body)
  return table.concat({
    "local Services = require(\"lib.services\")",
    "local options = Services.optionDeclarations(" .. SWAY .. ").services",
    "return {",
    OPTIONS,
    "    services = options,",
    "  },",
    "  config = { archLua = { hostName = \"t\" }, " .. body .. " },",
    "}",
    "",
  }, "\n")
end

--- A profile that declares `services` itself, the way the bundled example and
-- every scaffolded profile do: the layer must stay out of its way.
local function looseProfile(body)
  return table.concat({
    "return {",
    OPTIONS,
    "    services = { type = types.attrsOf(types.attrs), default = {} },",
    "  },",
    "  config = { archLua = { hostName = \"t\" }, " .. body .. " },",
    "}",
    "",
  }, "\n")
end

local function repo(hostSrc)
  return {
    ["flake-or-init.lua"] = 'return { default = "t", hosts = { t = "hosts/t.lua" } }',
    ["hosts/t.lua"] = hostSrc,
  }
end

local function manifest(hostSrc)
  return Helpers.plan(repo(hostSrc), { host = "t" })
end

local function manifestErr(hostSrc, needle)
  return H.raises(function() manifest(hostSrc) end, needle)
end

local function sandbox(hostSrc, fn)
  Helpers.withRepo(repo(hostSrc), function(root)
    os.execute("mkdir -p '" .. root .. "/fakeroot'")
    local fake = root .. "/fakeroot"
    local tools = Helpers.fakeTools(fake)
    local env = { repo = root, root = fake, tools = tools }
    function env.read(rel)
      local f = io.open(fake .. rel, "r")
      if not f then return nil end
      local content = f:read("a")
      f:close()
      return content
    end
    function env.cli(args)
      local out, code, err = Helpers.cli(args .. " --root-dir " .. fake, root,
        { ARCH_LUA_TOOLPATH = tools.toolPath })
      return out .. (err or ""), code
    end
    function env.log() return Helpers.state(tools, "log") end
    fn(env)
  end)
end

H.describe("services/manifest", function()
  H.it("turns one declaration into packages, a unit, a group and memberships", function()
    local built = manifest(typedProfile(
      [[services = { docker = { enable = true, users = { "brahyan" } } }]]))
    local m = built.manifest
    H.eq(m.services.enabled, { "docker" })
    H.eq(m.packages.explicit, { "docker" })
    H.eq(m.systemd.services["docker.socket"].enable, true)
    H.ok(m.users.groups.docker ~= nil, "the docker group is declared")
    H.eq(m.users.users.brahyan.groups, { "docker" })
  end)

  H.it("contributes nothing while the service is off", function()
    local built = manifest(typedProfile([[services = { docker = { enable = false } }]]))
    H.eq(built.manifest.services.enabled, {})
    H.eq(#built.manifest.packages.explicit, 0)
    H.eq(next(built.manifest.systemd.services), nil)
  end)

  H.it("builds the service's own file from its own options", function()
    local built = manifest(typedProfile([[
services = { openssh = { enable = true, port = 2222, permitRootLogin = "prohibit-password" } }]]))
    local file
    for _, f in ipairs(built.manifest.files) do
      if f.path == "/etc/ssh/sshd_config.d/50-arch-lua.conf" then file = f end
    end
    H.ok(file ~= nil, "the drop-in is in the manifest")
    H.eq(file.mode, "0600")
    H.contains(file.text, "Port 2222")
    H.contains(file.text, "PermitRootLogin prohibit-password")
    H.contains(file.text, "PasswordAuthentication no")
  end)

  H.it("raises the service's warnings as manifest warnings", function()
    local built = manifest(typedProfile([[services = { tailscale = { enable = true } }]]))
    H.ok(#built.warnings >= 1, "a warning is there")
    H.contains(built.warnings[1], "services.tailscale")
    H.contains(built.warnings[1], "tailscale up")
  end)

  H.it("keeps a profile's own `services.<name>` out of it", function()
    local built = manifest(looseProfile([[services = { sway = { enable = true } }]]))
    H.eq(built.manifest.services.enabled, {})
    H.eq(#built.manifest.packages.explicit, 0)
  end)
end)

H.describe("services/errors", function()
  H.it("says which key a service does not have", function()
    -- with the typed tree the option tree gets there first, with the siblings
    manifestErr(typedProfile([[services = { docker = { enable = true, user = { "brahyan" } } }]]),
      "option 'services.docker.user' does not exist")
    -- a profile that declares `services` as a plain attrset is checked by the
    -- services layer instead, which can still say "did you mean"
    local msg = manifestErr(looseProfile(
      [[services = { docker = { enable = true, user = { "brahyan" } } }]]),
      "services.docker has no option 'user'")
    H.contains(msg, "did you mean 'users'")
  end)

  H.it("type-checks a service option", function()
    manifestErr(typedProfile([[services = { openssh = { enable = true, port = "2222" } }]]),
      "expected a port (0-65535), got a string")
    manifestErr(looseProfile([[services = { openssh = { enable = true, port = "2222" } }]]),
      "services.openssh.port: expected")
  end)

  H.it("warns instead of silently ignoring a near-miss service name", function()
    local built = manifest(looseProfile([[services = { dockr = { enable = true } }]]))
    H.eq(#built.manifest.packages.explicit, 0)
    local found = false
    for _, w in ipairs(built.warnings) do
      if w:find("services.dockr", 1, true) and w:find("docker", 1, true) then found = true end
    end
    H.ok(found, "the typo is named: " .. table.concat(built.warnings, " | "))
  end)

  H.it("refuses a service file the profile also declares", function()
    manifestErr(typedProfile([[
files = { ["/etc/ssh/sshd_config.d/50-arch-lua.conf"] = { text = "mine\n" } },
services = { openssh = { enable = true } }]]), "both declare")
  end)
end)

H.describe("services/merge", function()
  H.it("merges a service's group membership with the profile's", function()
    local built = manifest(typedProfile([[
users = {
  groups = { wheel = {} },
  users = { brahyan = { groups = { "wheel" }, shell = "/bin/zsh" } },
},
services = { docker = { enable = true, users = { "brahyan" } } }]]))
    local spec = built.manifest.users.users.brahyan
    H.eq(spec.shell, "/bin/zsh", "the profile still wins on fields it sets")
    local groups = table.concat(spec.groups, ",")
    H.contains(groups, "wheel")
    H.contains(groups, "docker")
  end)
end)

H.describe("services/apply", function()
  H.it("installs, enables and creates what the service declared", function()
    sandbox(typedProfile(
      [[services = { docker = { enable = true, users = { "brahyan" } } }]]), function(env)
      local out, code = env.cli("apply --yes")
      H.eq(code, 0, out)
      H.contains(out, "services    docker")

      local log = env.log()
      H.contains(log, "pacman -S --needed --noconfirm docker")
      H.contains(log, "systemctl --root=" .. env.root .. " enable docker.socket")
      H.contains(log, "groupadd --root " .. env.root .. " docker")
      H.contains(log, "useradd --root " .. env.root .. " -m -G docker brahyan")
      H.contains(env.read("/etc/passwd"), "brahyan:")
    end)
  end)

  H.it("reports a service warning on apply, not only on plan", function()
    sandbox(typedProfile([[services = { openssh = { enable = true, port = 2222 } }]]),
      function(env)
        local out, code = env.cli("apply --yes")
        H.eq(code, 0, out)
        H.contains(out, "services.openssh")
        H.contains(out, "open that port")
        H.contains(env.read("/etc/ssh/sshd_config.d/50-arch-lua.conf"), "Port 2222")
      end)
  end)
end)
