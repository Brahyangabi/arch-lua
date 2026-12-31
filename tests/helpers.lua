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

--- Run the CLI in a subprocess and capture output + exit code.
function Helpers.cli(args, cwd)
  local repo = H.REPO
  if not repo then
    local src = debug.getinfo(1, "S").source:match("^@(.*)$") or "."
    repo = src:match("^(.*)/[^/]*$") or "."
    repo = repo:match("^(.*)/[^/]*$") or "."
  end
  local cmd = string.format("cd %s && %s %s %s 2>&1",
    shellQuote(cwd or repo),
    shellQuote(H.LUA),
    shellQuote(repo .. "/bin/arch-lua"),
    args or "")
  local pipe = assert(io.popen(cmd .. "; echo \"__EXIT:$?\""))
  local out = pipe:read("a")
  pipe:close()
  local code = tonumber(out:match("__EXIT:(%d+)%s*$") or "?")
  out = out:gsub("__EXIT:%d+%s*$", "")
  return out, code
end

return Helpers
