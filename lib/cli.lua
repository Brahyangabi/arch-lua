-- lib/cli.lua -- the `arch-lua` command line.
--
-- Reporting only: the evaluator is pure, and `init` writes nothing outside the
-- directory it is pointed at. No command here changes the system.

local U = require("lib.util")
local Json = require("lib.json")
local Eval = require("lib.eval")
local Plan = require("lib.plan")
local Options = require("lib.options")
local Modules = require("lib.modules")
local FlakeRef = require("lib.flakeref")
local Lock = require("lib.lock")
local Scaffold = require("lib.scaffold")
local VERSION = require("lib.version")

local M = {}

local VALUE_FLAGS = {
  host = true, repo = true, entry = true, out = true,
}

local USAGE = [==[
arch-lua -- declarative Arch Linux, evaluated in Lua

usage: arch-lua <command> [path[#host]] [options]

commands:
  init [DIR]          create a working profile in DIR (default: .)
  plan                render the desired-state manifest (default; dry run)
  eval                print the fully resolved config as JSON
  check               evaluate and report assertions/warnings
  flake               show the entry file: default host, hosts, inputs, lock
  lock                re-pin the entry file's `inputs` into arch-lua.lock
  options             list every declared option
  hosts               list hosts from flake-or-init.lua
  version             print the version

flake-style selection (the same idea as `nixos-rebuild --flake .#host`):
  arch-lua plan              default host, repo found above the cwd
  arch-lua plan .#desktop    host "desktop" from the repo in .
  arch-lua plan /srv/cfg#web host "web" from /srv/cfg

options:
  --host NAME         host to evaluate (default: the entry file's `default`)
  --repo DIR          config repository root (default: found by walking up
                      from the current directory for flake-or-init.lua)
  --entry FILE        entry file name (default: flake-or-init.lua)
  --json              machine readable output
  --defs              with `eval`: also show which module defined what
  --out FILE          write output to a file instead of stdout

init options:
  --from-system       seed packages from the running machine (pacman -Qqen)
  --no-sway           generate the profile with sway disabled
  --force             overwrite existing files that differ

  -h, --help          this text
]==]

local function parseArgs(argv)
  local positional, flags = {}, {}
  local i = 1
  while i <= #argv do
    local a = argv[i]
    local key, val = a:match("^%-%-([%w%-]+)=(.*)$")
    if key then
      flags[key] = val
    elseif a:match("^%-%-") then
      key = a:sub(3)
      local nxt = argv[i + 1]
      if VALUE_FLAGS[key] and nxt and not nxt:match("^%-%-") then
        flags[key] = nxt
        i = i + 1
      else
        flags[key] = true
      end
    elseif a == "-h" then
      flags.help = true
    else
      positional[#positional + 1] = a
    end
    i = i + 1
  end
  return positional, flags
end

local function fileExists(p)
  local f = io.open(p, "r")
  if f then
    f:close()
    return true
  end
  return false
end

local function cwd()
  return os.getenv("PWD") or "."
end

local function readFile(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local content = f:read("a")
  f:close()
  return content
end

--- Locate the config repo: flake reference, --repo, $ARCH_LUA_REPO, then walk
-- up from the cwd looking for the entry file.
local function resolveRoot(flags, entryName, scriptDir, ref)
  if ref and ref.path then
    local root = U.absPath(cwd(), ref.path)
    if not fileExists(root .. "/" .. entryName) then
      error(string.format("arch-lua: no %s in %s", entryName, root), 0)
    end
    return root
  end
  if flags.repo then
    return U.absPath(cwd(), flags.repo)
  end
  local env = os.getenv("ARCH_LUA_REPO")
  if env and env ~= "" then
    return U.absPath(cwd(), env)
  end
  local dir = U.normalizePath(cwd())
  while true do
    if fileExists(dir .. "/" .. entryName) then return dir end
    local parent = dir:match("^(.*)/[^/]*$")
    if not parent or parent == "" or parent == dir then break end
    dir = parent
  end
  -- fall back to the directory holding the tool (dev checkout layout)
  local dev = (scriptDir or "."):match("^(.*)/[^/]*$")
  if dev and fileExists(dev .. "/" .. entryName) then return U.absPath(cwd(), dev) end
  return nil
end

local function writeOut(text, flags)
  flags = flags or {}
  if flags.out then
    local f, err = io.open(flags.out, "w")
    if not f then error("arch-lua: cannot write " .. tostring(err), 0) end
    f:write(text)
    if text:sub(-1) ~= "\n" then f:write("\n") end
    f:close()
    io.stderr:write("wrote " .. flags.out .. "\n")
  else
    io.write(text, "\n")
  end
end

local function reportWarnings(result)
  for _, w in ipairs(result.warnings) do
    io.stderr:write(string.format("warning: %s (%s)\n", w.message, w.origin))
  end
end

local function failAssertions(result)
  if #result.assertions == 0 then return end
  for _, a in ipairs(result.assertions) do
    io.stderr:write(string.format("error: %s (%s)\n", a.message, a.origin))
  end
  error(string.format("arch-lua: %d assertion(s) failed; config not applied",
    #result.assertions), 0)
end

--- Warn when arch-lua.lock no longer matches the entry file's inputs.
local function reportLock(root, inputs)
  local status = Lock.check(root, inputs)
  if status.status == "ok" then return end
  io.stderr:write("warning: " .. Lock.describe(status) .. "\n")
  io.stderr:write("  run: arch-lua lock\n")
end

--- Evaluate the selected host. Returns result, root.
local function evaluate(flags, scriptDir, ref)
  local entryName = flags.entry or "flake-or-init.lua"
  local root = resolveRoot(flags, entryName, scriptDir, ref)
  if not root then
    error(string.format(
      "arch-lua: no config repo found (looked for %s upwards from %s)\n" ..
      "  run 'arch-lua init' here to create one, or pass --repo DIR / .#host",
      entryName, cwd()), 0)
  end

  local host = FlakeRef.pickHost(ref, flags.host)
  if not host then
    local entry = Modules.loadEntry(root, entryName)
    host = entry.default or U.sortedKeys(entry.hosts)[1]
  end

  local result = Eval.evaluate({ root = root, entry = entryName, host = host })
  result.root = root
  return result
end

-- Commands ---------------------------------------------------------------

local commands = {}

commands.init = function(flags, scriptDir, positional)
  local dir = positional[2] or "."
  local root = U.absPath(cwd(), dir)
  local host = flags.host and Scaffold.sanitizeName(flags.host, "host name") or Scaffold.detectHostName()

  local notes = {}
  local packages, aur, user
  if flags["from-system"] then
    local native, foreign, why = Scaffold.readInstalled()
    if not native then
      notes[#notes + 1] = why
      notes[#notes + 1] = "starting from the base package set only"
    else
      packages = Scaffold.seedPackages(native)
      aur = foreign or {}
      user = user or Scaffold.detectUser()
      notes[#notes + 1] = string.format("seeded %d package(s) from this machine",
        #packages + #(aur or {}))
    end
  end

  local actions = Scaffold.write(root, {
    host = host,
    packages = packages or {},
    aurPackages = aur or {},
    user = user,
    sway = not flags["no-sway"],
    force = flags.force and true or false,
  })

  -- the lock is derived from what is on disk now
  local entryName = flags.entry or "flake-or-init.lua"
  local entryInputs = {}
  local okLoad, entry = pcall(Modules.loadEntry, root, entryName)
  if okLoad and type(entry) == "table" and type(entry.inputs) == "table" then
    entryInputs = entry.inputs
  end
  local lockAction = Lock.sync(root, entryInputs)
  actions[#actions + 1] = { path = Lock.FILE, action = lockAction }

  local created, unchanged = 0, 0
  for _, a in ipairs(actions) do
    if a.action == "unchanged" then
      unchanged = unchanged + 1
      io.write(string.format("  %-10s %s\n", "keep", a.path))
    else
      created = created + 1
      io.write(string.format("  %-10s %s\n", a.action, a.path))
    end
  end

  io.write(string.format("\nprofile '%s' in %s (%d written, %d unchanged)\n",
    host, root, created, unchanged))
  for _, note in ipairs(notes) do
    io.stderr:write("note: " .. note .. "\n")
  end
  local hostFile
  if root == cwd() then
    hostFile = "hosts/" .. host .. ".lua"
  elseif root:sub(1, #cwd() + 1) == cwd() .. "/" then
    hostFile = root:sub(#cwd() + 2) .. "/hosts/" .. host .. ".lua"
  else
    hostFile = root .. "/hosts/" .. host .. ".lua"
  end
  io.write(string.format([[
next:
  1. edit %s   (the only machine-specific file)
  2. arch-lua plan
  3. git add -A && git commit -m "profile: %s"
]], hostFile, host))
  return 0
end

commands.plan = function(flags, scriptDir, positional)
  local result = evaluate(flags, scriptDir, FlakeRef.parse(positional[2]))
  reportWarnings(result)
  reportLock(result.root, result.entry.inputs)
  failAssertions(result)
  local built = Plan.build(result.config, { host = result.host })
  for _, w in ipairs(built.warnings or {}) do
    io.stderr:write("warning: " .. w .. "\n")
  end
  if flags.json then
    writeOut(Json.encode(built.manifest, { indent = 2 }), flags)
  else
    writeOut(Plan.render(built), flags)
  end
end

commands.eval = function(flags, scriptDir, positional)
  local result = evaluate(flags, scriptDir, FlakeRef.parse(positional[2]))
  reportWarnings(result)
  reportLock(result.root, result.entry.inputs)
  failAssertions(result)
  if flags.json or not flags.defs then
    writeOut(Json.encode(result.config, { indent = 2 }), flags)
  end
  if flags.defs then
    local lines = { "host: " .. result.host, "modules:" }
    for _, m in ipairs(result.modules) do lines[#lines + 1] = "  " .. m.rel end
    lines[#lines + 1] = ""
    for _, key in ipairs(U.sortedKeys(result.provenance)) do
      local p = result.provenance[key]
      local encoded = Json.encode(p.value)
      if #encoded > 160 then encoded = encoded:sub(1, 157) .. "..." end
      lines[#lines + 1] = string.format("%s = %s", key, encoded)
      if p.usedDefault then lines[#lines + 1] = "  (default)" end
      for _, d in ipairs(p.active) do
        lines[#lines + 1] = string.format("  %s  priority %d", d.origin, d.prio)
      end
    end
    writeOut(table.concat(lines, "\n"), flags)
  end
end

commands.check = function(flags, scriptDir, positional)
  local result = evaluate(flags, scriptDir, FlakeRef.parse(positional[2]))
  reportWarnings(result)
  reportLock(result.root, result.entry.inputs)
  if #result.assertions > 0 then
    failAssertions(result)
  end
  writeOut(string.format("ok: %s evaluated, %d options, %d module(s), 0 assertion failures",
    result.host, result.optionCount, #result.modules), flags)
end

commands.flake = function(flags, scriptDir, positional)
  local entryName = flags.entry or "flake-or-init.lua"
  local root = resolveRoot(flags, entryName, scriptDir, FlakeRef.parse(positional[2]))
  if not root then error("arch-lua: no config repo found (try 'arch-lua init')", 0) end
  local entry = Modules.loadEntry(root, entryName)
  local status = Lock.check(root, entry.inputs)

  if flags.json then
    writeOut(Json.encode({
      entry = root .. "/" .. entryName,
      default = entry.default,
      hosts = entry.hosts,
      inputs = entry.inputs or {},
      lock = { status = status.status, detail = status.stale, reason = status.reason },
    }, { indent = 2 }), flags)
    return
  end

  local out = {
    string.format("%-9s %s", "flake", root .. "/" .. entryName),
    string.format("%-9s %s", "default", tostring(entry.default or "(none)")),
  }
  local first = true
  for _, name in ipairs(U.sortedKeys(entry.hosts)) do
    out[#out + 1] = string.format("%-9s %s -> %s", first and "hosts" or "",
      name, entry.hosts[name])
    first = false
  end

  local inputNames = U.sortedKeys(entry.inputs or {})
  if #inputNames == 0 then
    out[#out + 1] = string.format("%-9s %s", "inputs", "(none declared)")
  end
  for _, name in ipairs(inputNames) do
    out[#out + 1] = string.format("%-9s %s = %s", name == inputNames[1] and "inputs" or "",
      name, Json.encode(entry.inputs[name]))
  end
  out[#out + 1] = string.format("%-9s %s", "lock", Lock.describe(status))
  writeOut(table.concat(out, "\n"), flags)
end

commands.lock = function(flags, scriptDir, positional)
  local entryName = flags.entry or "flake-or-init.lua"
  local root = resolveRoot(flags, entryName, scriptDir, FlakeRef.parse(positional[2]))
  if not root then error("arch-lua: no config repo found (try 'arch-lua init')", 0) end
  local entry = Modules.loadEntry(root, entryName)
  local action = Lock.sync(root, entry.inputs or {})
  local n = 0
  for _ in pairs(entry.inputs or {}) do n = n + 1 end
  writeOut(string.format("%s: %s (%d input%s)", Lock.FILE, action, n, n == 1 and "" or "s"), flags)
end

commands.options = function(flags, scriptDir, positional)
  local entryName = flags.entry or "flake-or-init.lua"
  local ref = FlakeRef.parse(positional[2])
  local root = resolveRoot(flags, entryName, scriptDir, ref)
  if not root then error("arch-lua: no config repo found", 0) end
  local host = FlakeRef.pickHost(ref, flags.host)
  if not host then
    local entry = Modules.loadEntry(root, entryName)
    host = entry.default or U.sortedKeys(entry.hosts)[1]
  end
  local loaded = Modules.load(root, entryName, host)
  local reg = Options.new()
  for _, mod in ipairs(loaded.modules) do
    if mod.options then Options.addModule(reg, mod.options, mod.rel) end
  end

  local rows = {}
  for _, node in ipairs(Options.leaves(reg)) do
    rows[#rows + 1] = {
      key = node.key,
      type = node.type.name,
      default = node.hasDefault and Json.encode(node.default) or "-",
      description = node.description or "",
      origin = node.declOrigin or "",
    }
  end
  table.sort(rows, function(a, b) return a.key < b.key end)

  if flags.json then
    writeOut(Json.encode(rows, { indent = 2 }), flags)
    return
  end
  local out = { string.format("%-40s %-24s %-12s %s", "option", "type", "default", "declared in") }
  for _, r in ipairs(rows) do
    local def = r.default
    if #def > 11 then def = def:sub(1, 8) .. "..." end
    out[#out + 1] = string.format("%-40s %-24s %-12s %s", r.key, r.type, def, r.origin)
    if r.description ~= "" then
      out[#out + 1] = string.format("%-40s %s", "", r.description)
    end
  end
  writeOut(table.concat(out, "\n"), flags)
end

commands.hosts = function(flags, scriptDir, positional)
  local entryName = flags.entry or "flake-or-init.lua"
  local root = resolveRoot(flags, entryName, scriptDir, FlakeRef.parse(positional[2]))
  if not root then error("arch-lua: no config repo found (try 'arch-lua init')", 0) end
  local entry = Modules.loadEntry(root, entryName)
  if flags.json then
    writeOut(Json.encode(entry.hosts, { indent = 2 }), flags)
    return
  end
  local out = {}
  for _, name in ipairs(U.sortedKeys(entry.hosts)) do
    local mark = (name == entry.default) and " (default)" or ""
    out[#out + 1] = string.format("%-16s %s%s", name, entry.hosts[name], mark)
  end
  writeOut(table.concat(out, "\n"), flags)
end

commands.version = function(flags)
  writeOut("arch-lua " .. VERSION, flags)
end

--- Run the CLI. Returns the process exit code.
function M.main(argv, scriptDir)
  local positional, flags = parseArgs(argv)
  local command = positional[1] or "plan"

  if flags.help or command == "help" then
    io.write(USAGE)
    return 0
  end

  local handler = commands[command]
  if not handler then
    io.stderr:write(string.format("arch-lua: unknown command '%s'\n\n%s",
      tostring(command), USAGE))
    return 2
  end

  local ok, err = pcall(handler, flags, scriptDir, positional)
  if not ok then
    local msg = tostring(err)
    if not msg:match("^arch%-lua:") then msg = "arch-lua: " .. msg end
    io.stderr:write(msg .. "\n")
    return 1
  end
  return 0
end

return M
