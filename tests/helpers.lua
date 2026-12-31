-- tests/helpers.lua -- build throwaway config repos and evaluate them.

local H = require("harness")

local Helpers = {}

local function shellQuote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

local function mkdirp(path)
  os.execute("mkdir -p " .. shellQuote(path))
end

--- Write `files` (path -> content) into a fresh temp dir, call fn(root),
-- then remove the dir. Errors inside fn are propagated.
function Helpers.withRepo(files, fn)
  local base = os.tmpname()
  os.remove(base)
  mkdirp(base)
  for rel, content in pairs(files) do
    local abs = base .. "/" .. rel
    local dir = abs:match("^(.*)/[^/]*$")
    if dir then mkdirp(dir) end
    local f = assert(io.open(abs, "w"), "cannot write " .. abs)
    f:write(content)
    f:close()
  end
  local ok, err = pcall(fn, base)
  os.execute("rm -rf " .. shellQuote(base))
  if not ok then error(err, 0) end
end

--- Wrap a single host module into a minimal repo.
function Helpers.repo(hostSrc, extra)
  local files = {
    ["flake-or-init.lua"] = 'return { default = "t", hosts = { t = "hosts/t.lua" } }',
    ["hosts/t.lua"] = hostSrc,
  }
  for k, v in pairs(extra or {}) do files[k] = v end
  return files
end

--- Evaluate the given repo and return the Eval result.
function Helpers.eval(files, opts)
  opts = opts or {}
  local result
  Helpers.withRepo(files, function(root)
    local Eval = require("lib.eval")
    result = Eval.evaluate({
      root = root,
      entry = opts.entry or "flake-or-init.lua",
      host = opts.host or "t",
    })
  end)
  return result
end

--- Evaluate expecting an error; returns the message.
function Helpers.evalErr(files, needle, opts)
  return H.raises(function() Helpers.eval(files, opts) end, needle)
end

--- Build a plan from a repo.
function Helpers.plan(files, opts)
  local result = Helpers.eval(files, opts)
  local Plan = require("lib.plan")
  return Plan.build(result.config, { host = result.host }), result
end

--- Install the stateful fake tools (pacman, systemctl, groupadd, useradd,
-- usermod) bound to `root`, and return { toolPath, root, stateDir }.
-- The tools are real shell scripts, so the pipeline under test is the real one:
-- only the operating system is fake.
function Helpers.fakeTools(root)
  local toolsDir = root .. "/.tools"
  mkdirp(toolsDir)
  local names = { "pacman", "pacman-key", "systemctl", "groupadd", "useradd", "usermod" }
  for _, name in ipairs(names) do
    local src = assert(io.open(H.TESTS .. "/fixtures/fakebin/" .. name, "r"))
    local content = src:read("a")
    src:close()
    local dst = assert(io.open(toolsDir .. "/" .. name, "w"))
    dst:write(content)
    dst:close()
    os.execute("chmod +x " .. shellQuote(toolsDir .. "/" .. name))
  end

  local stateDir = root .. "/.state"
  mkdirp(stateDir)
  for _, f in ipairs({ "explicit", "foreign", "versions", "enabled", "log", "deps",
                       "keys", "signed" }) do
    local fh = assert(io.open(stateDir .. "/" .. f, "a"))
    fh:close()
  end
  mkdirp(root .. "/etc")
  mkdirp(root .. "/etc/systemd/system")
  -- a pacman database marks the directory as a real target, so package
  -- actions are planned instead of skipped
  mkdirp(root .. "/var/lib/pacman")

  local env = assert(io.open(toolsDir .. "/state.env", "w"))
  env:write(string.format('ROOT=%q\nSTATE=%q\n', root, stateDir))
  env:close()

  return { toolPath = toolsDir, root = root, stateDir = stateDir }
end

--- Read one of the fake tools' state files (explicit, enabled, log, ...).
function Helpers.state(tools, name)
  local f = io.open(tools.stateDir .. "/" .. name, "r")
  if not f then return "" end
  local content = f:read("a")
  f:close()
  return content
end

--- Run the CLI in a subprocess and capture output + exit code.
function Helpers.cli(args, cwd, env)
  local repo = H.REPO
  if not repo then
    local src = debug.getinfo(1, "S").source:match("^@(.*)$") or "."
    repo = src:match("^(.*)/[^/]*$") or "."
    repo = repo:match("^(.*)/[^/]*$") or "."
  end
  local prefix = ""
  for k, v in pairs(env or {}) do
    prefix = prefix .. string.format("%s=%s ", k, shellQuote(v))
  end
  local errFile = os.tmpname()
  local cmd = string.format("cd %s && %s%s %s %s 2>%s",
    shellQuote(cwd or repo),
    prefix,
    shellQuote(H.LUA),
    shellQuote(repo .. "/bin/arch-lua"),
    args or "",
    shellQuote(errFile))
  local pipe = assert(io.popen(cmd .. '; echo "__EXIT:$?"'))
  local out = pipe:read("a")
  pipe:close()
  local errHandle = io.open(errFile, "r")
  local err = errHandle and errHandle:read("a") or ""
  if errHandle then errHandle:close() end
  os.remove(errFile)
  local code = tonumber(out:match("__EXIT:(%d+)%s*$") or "?")
  out = out:gsub("__EXIT:%d+%s*$", "")
  return out, code, err
end

--- Like Helpers.cli, but with stderr folded into the returned text.
function Helpers.cliText(args, cwd, env)
  local out, code, err = Helpers.cli(args, cwd, env)
  return out .. (err or ""), code
end

return Helpers
