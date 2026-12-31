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
    H.eq(m.packages.explicit, { "docker", "docker-compose" })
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

-- Conformance over every definition ---------------------------------------
--
-- The services layer's value is that a definition is *only* data: if it cannot
-- be expanded, or if two of them claim the same unit or file, that is a bug in
-- the definition and this is where it surfaces.

local Services = require("lib.services")

H.describe("services/registry", function()
  H.it("keeps the builtin list sorted and complete", function()
    local files = {}
    local pipe = assert(io.popen("ls -1 " .. H.REPO .. "/lib/services | sed 's/\\.lua$//'"))
    for line in pipe:lines() do
      if line ~= "" and line ~= "init" then files[#files + 1] = line end
    end
    pipe:close()
    table.sort(files)
    H.eq(Services.BUILTIN, files, "M.BUILTIN lists every file, sorted")
  end)

  H.it("every definition loads, matches its file, and has a summary", function()
    for _, name in ipairs(Services.names()) do
      local def = Services.get(name)
      H.eq(def.name, name, name .. ".lua declares its own name")
      H.ok(type(def.summary) == "string" and #def.summary > 20, name .. " has a real summary")
      for key, decl in pairs(def.options or {}) do
        H.ok(type(decl) == "table" and decl.type ~= nil,
          string.format("%s.%s has a type", name, key))
        H.ok(type(decl.description) == "string" and #decl.description > 5,
          string.format("%s.%s has a description", name, key))
      end
    end
  end)

  H.it("expands every service with its own defaults", function()
    for _, name in ipairs(Services.names()) do
      local ok, err = pcall(Services.expand, { [name] = { enable = true } })
      H.ok(ok, name .. " expands: " .. tostring(err))
    end
  end)

  H.it("expands all of them at once without claiming the same unit or file", function()
    local all = {}
    for _, name in ipairs(Services.names()) do all[name] = { enable = true } end
    local ok, expansion = pcall(Services.expand, all)
    H.ok(ok, "every service at once: " .. tostring(expansion))
    H.eq(#expansion.enabled, #Services.names())
    H.ok(#expansion.packages > 30, "the union brings packages")
  end)

  H.it("only writes absolute paths, and each one exactly once", function()
    local all = {}
    for _, name in ipairs(Services.names()) do all[name] = { enable = true } end
    local expansion = Services.expand(all)
    for path, entry in pairs(expansion.files) do
      H.ok(path:sub(1, 1) == "/", "absolute path: " .. path)
      H.ok(type(entry.spec.text) == "string" and #entry.spec.text > 0,
        path .. " has content")
      H.ok(entry.origin:match("^services%.") ~= nil, path .. " says where it came from")
    end
  end)

  H.it("never enables a unit that does not look like a unit", function()
    local all = {}
    for _, name in ipairs(Services.names()) do all[name] = { enable = true } end
    local expansion = Services.expand(all)
    local kinds = { service = true, socket = true, timer = true, path = true }
    for unit, origin in pairs(expansion.units) do
      local suffix = unit:match("%.([%a]+)$")
      H.ok(suffix ~= nil and kinds[suffix] == true,
        string.format("%s from %s is a unit name", unit, origin))
    end
  end)
end)

H.describe("services/samba", function()
  local function expand(config, key)
    local e = Services.expand(config)
    return key and e.files[key].spec.text or e
  end

  H.it("renders a share with the defaults that smb.conf needs", function()
    local text = expand({ samba = { enable = true, shares = {
      media = { path = "/srv/media", readOnly = true, users = { "brahyan" } },
    } } }, "/etc/samba/smb.conf")
    H.ok(text:find("%[global%]"), "has a global section")
    H.ok(text:find("server min protocol = SMB2"), "refuses SMB1")
    H.ok(text:find("%[media%]"), "declares the share")
    H.ok(text:find("read only = yes"), "honours readOnly")
    H.ok(text:find("guest ok = no"), "guest access is off unless asked for")
    H.ok(text:find("valid users = brahyan"), "lists the valid users")
    H.ok(text:find("path = /srv/media"), "writes the path")
  end)

  H.it("names the share that has no path instead of writing path = nil", function()
    local ok, err = pcall(Services.expand, { samba = { enable = true, shares = {
      media = { readOnly = true },
    } } })
    H.ok(not ok, "a share without a path is an error")
    H.ok(tostring(err):find("services.samba.shares.media has no 'path'", 1, true) ~= nil,
      tostring(err))
  end)

  H.it("writes nothing but smb.conf, and leaves the package's file alone", function()
    local e = expand({ samba = { enable = true } })
    local paths = {}
    for path in pairs(e.files) do paths[#paths + 1] = path end
    H.eq(paths, { "/etc/samba/smb.conf" })
    H.ok(e.files["/etc/samba/smb.conf.default"] == nil,
      "smb.conf.default stays the package's")
  end)
end)

H.describe("services/fail2ban", function()
  H.it("writes a jail.d drop-in rather than touching jail.conf", function()
    local e = Services.expand({ fail2ban = { enable = true,
      jails = { "sshd", "apache-auth" }, maxretry = 3 } })
    H.ok(e.files["/etc/fail2ban/jail.conf"] == nil, "jail.conf is left alone")
    local text = e.files["/etc/fail2ban/jail.d/arch-lua.local"].spec.text
    H.ok(text:find("maxretry = 3"), "honours maxretry")
    H.ok(text:find("%[sshd%]") and text:find("%[apache%-auth%]"), "both jails enabled")
    H.ok(text:find("backend = systemd"), "reads the journal, which is where Arch logs")
  end)

  H.it("enables no jail when asked for none, and says so", function()
    local e = Services.expand({ fail2ban = { enable = true, jails = {} } })
    local text = e.files["/etc/fail2ban/jail.d/arch-lua.local"].spec.text
    H.ok(text:find("%[sshd%]") == nil, "no jail sections")
    local found = false
    for _, w in ipairs(e.warnings) do
      if w.message:find("fail2ban%-client status") then found = true end
    end
    H.ok(found, "the warning points at fail2ban-client status")
  end)
end)
