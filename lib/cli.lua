-- lib/cli.lua -- the `arch-lua` command line.
--
-- Everything here is reporting: the evaluator is pure, so no command in this
-- milestone can change the system.

local U = require("lib.util")
local Json = require("lib.json")
local Eval = require("lib.eval")
local Plan = require("lib.plan")
local Options = require("lib.options")
local Modules = require("lib.modules")
local VERSION = require("lib.version")

local M = {}

local VALUE_FLAGS = {
  host = true, repo = true, entry = true, out = true,
}

local USAGE = [[
arch-lua -- declarative Arch Linux, evaluated in Lua

usage: arch-lua <command> [options]

commands:
  plan                render the desired-state manifest (default; dry run)
  eval                print the fully resolved config as JSON
  check               evaluate and report assertions/warnings
  options             list every declared option
  hosts               list hosts from flake-or-init.lua
  version             print the version

options:
  --host NAME         host to evaluate (default: the entry file's `default`)
  --repo DIR          config repository root (default: found by walking up
                      from the current directory for flake-or-init.lua)
  --entry FILE        entry file name (default: flake-or-init.lua)
  --json              machine readable output
  --defs              with `eval`: also show which module defined what
  --out FILE          write output to a file instead of stdout
  -h, --help          this text
]]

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

--- Locate the config repo: --repo, $ARCH_LUA_REPO, then walk up from cwd.
local function findRepo(flags, entryName, scriptDir)
  if flags.repo then
    return flags.repo:gsub("/+$", "")
  end
  local env = os.getenv("ARCH_LUA_REPO")
  if env and env ~= "" then
    return env:gsub("/+$", "")
  end
  local cwd = os.getenv("PWD") or "."
  local dir = cwd
  while true do
    if fileExists(dir .. "/" .. entryName) then return dir end
    local parent = dir:match("^(.*)/[^/]*$")
    if not parent or parent == "" or parent == dir then break end
    dir = parent
  end
  -- fall back to the directory holding the tool (dev checkout layout)
  local dev = (scriptDir or "."):match("^(.*)/[^/]*$")
  if dev and fileExists(dev .. "/" .. entryName) then return dev end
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
  error(string.format("arch-lua: %d assertion(s) failed; config not applied", #result.assertions), 0)
end

local function evaluate(flags, scriptDir)
  local entryName = flags.entry or "flake-or-init.lua"
  local root = findRepo(flags, entryName, scriptDir)
  if not root then
    error(string.format(
      "arch-lua: no config repo found (looked for %s upwards from %s)\n" ..
      "  pass --repo DIR or set ARCH_LUA_REPO", entryName, os.getenv("PWD") or "."), 0)
  end

  local host = flags.host
  if not host then
    local entry = Modules.loadEntry(root, entryName)
    host = entry.default or U.sortedKeys(entry.hosts)[1]
  end

  return Eval.evaluate({ root = root, entry = entryName, host = host })
end

-- Commands ---------------------------------------------------------------

local commands = {}

commands.plan = function(flags, scriptDir)
  local result = evaluate(flags, scriptDir)
  reportWarnings(result)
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

commands.eval = function(flags, scriptDir)
  local result = evaluate(flags, scriptDir)
  reportWarnings(result)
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
      if #encoded > 160 then
        encoded = encoded:sub(1, 157) .. "..."
      end
      lines[#lines + 1] = string.format("%s = %s", key, encoded)
      if p.usedDefault then
        lines[#lines + 1] = "  (default)"
      end
      for _, d in ipairs(p.active) do
        lines[#lines + 1] = string.format("  %s  priority %d", d.origin, d.prio)
      end
    end
    writeOut(table.concat(lines, "\n"), flags)
  end
end

commands.check = function(flags, scriptDir)
  local result = evaluate(flags, scriptDir)
  reportWarnings(result)
  if #result.assertions > 0 then
    failAssertions(result)
  end
  writeOut(string.format("ok: %s evaluated, %d options, %d module(s), 0 assertion failures",
    result.host, result.optionCount, #result.modules), flags)
end

commands.options = function(flags, scriptDir)
  local entryName = flags.entry or "flake-or-init.lua"
  local root = findRepo(flags, entryName, scriptDir)
  if not root then error("arch-lua: no config repo found", 0) end
  local host = flags.host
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

commands.hosts = function(flags, scriptDir)
  local entryName = flags.entry or "flake-or-init.lua"
  local root = findRepo(flags, entryName, scriptDir)
  if not root then error("arch-lua: no config repo found", 0) end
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
    io.stderr:write(string.format("arch-lua: unknown command '%s'\n\n%s", tostring(command), USAGE))
    return 2
  end

  local ok, err = pcall(handler, flags, scriptDir)
  if not ok then
    local msg = tostring(err)
    if not msg:match("^arch%-lua:") then
      msg = "arch-lua: " .. msg
    end
    io.stderr:write(msg .. "\n")
    return 1
  end
  return 0
end

return M
