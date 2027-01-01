-- lib/inputs.lua -- fetching an input, and pinning what came back.
--
-- An input is a URL plus whatever the scheme needs. Two kinds can actually be
-- fetched, and one cannot:
--
--   path:../shared             a directory, copied
--   git+file:///srv/shared     a git repository, checked out at `rev`
--   git+https://host/x.git     same, over the network
--   github:owner/repo          same, expanded to https://github.com/owner/repo
--   https://archive.../repos   NOT fetchable: a package mirror is not a source
--                              tree. Pinned by its specification only.
--
-- The lock records two things about an input: the digest of its
-- *specification* (lib/lock.lua, so drift is visible) and, once fetched, a
-- `resolved` entry with the commit that was checked out and a digest of the
-- *bytes* that came back. That is the honest version of `narHash`: the same
-- tree from git or from a directory digests identically, because the digest is
-- over content, not over where it came from.
--
-- Nothing here is required to write to the system: everything lands in a cache
-- directory (ARCH_LUA_INPUTS_DIR, else $XDG_CACHE_HOME/arch-lua/inputs). A
-- fetch is a side effect on the cache only, which is why `plan` is allowed to
-- do it when an import needs a tree -- and why an apply on a machine with no
-- network still works from what the cache already has.

local U = require("lib.util")
local Json = require("lib.json")
local Sha = require("lib.sha256")

local M = {}

local function q(s) return U.shellQuote(tostring(s)) end

local function fail(fmt, ...)
  error("arch-lua: " .. string.format(fmt, ...), 0)
end

--- Run a command, return ok, output.
local function sh(cmd)
  local pipe = io.popen(cmd .. " 2>&1")
  if not pipe then return false, "could not spawn: " .. cmd end
  local out = pipe:read("a") or ""
  local ok = pipe:close()
  return ok and true or false, out
end

local function isDir(path)
  local ok = os.execute("test -d " .. q(path))
  return ok == true or ok == 0
end

local function readFile(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local content = f:read("a")
  f:close()
  return content
end

local function writeFile(path, content)
  local dir = path:match("^(.*)/[^/]*$")
  if dir and dir ~= "" then os.execute("mkdir -p " .. q(dir)) end
  local f, err = io.open(path, "wb")
  if not f then return nil, tostring(err) end
  f:write(content)
  f:close()
  return true
end

-- Parsing -----------------------------------------------------------------

--- Is this revision already a full commit id?
local function isCommit(rev)
  return type(rev) == "string" and rev:match("^%x+$") ~= nil and #rev == 40
end

--- Normalise one declared input.
--
-- Returns { name, kind, url, location, ref, raw }. `kind` is one of
-- "git", "path" or "opaque". Errors only on inputs that are malformed, never
-- on ones that are merely unfetchable: an Arch mirror is a legitimate input.
function M.parse(name, spec, root)
  if type(spec) ~= "table" then
    fail("input '%s' must be a table like { url = ..., rev = ... }", tostring(name))
  end
  local url = spec.url
  if type(url) ~= "string" or url == "" then
    fail("input '%s' has no `url`", tostring(name))
  end

  local parsed = { name = name, raw = spec, ref = spec.rev, root = root }

  local pathLoc = url:match("^path:(.*)$")
  if pathLoc then
    parsed.kind = "path"
    parsed.url = url
    parsed.location = pathLoc
    if pathLoc == "" then fail("input '%s': `path:` names no directory", name) end
    return parsed
  end

  local owner, repo = url:match("^github:([^/]+)/(.+)$")
  if owner then
    parsed.kind = "git"
    parsed.url = url
    parsed.location = string.format("https://github.com/%s/%s", owner, repo)
    if not parsed.location:match("%.git$") then parsed.location = parsed.location .. ".git" end
    return parsed
  end

  local gitLoc = url:match("^git%+(.*)$")
  if gitLoc then
    parsed.kind = "git"
    parsed.url = url
    parsed.location = gitLoc
    return parsed
  end

  if url:match("^git://") or url:match("^file://") then
    parsed.kind = "git"
    parsed.url = url
    parsed.location = url
    return parsed
  end

  parsed.kind = "opaque"
  parsed.url = url
  parsed.location = nil
  return parsed
end

--- Is this input one we can actually fetch?
function M.fetchable(parsed)
  return parsed.kind == "git" or parsed.kind == "path"
end

--- One line for `arch-lua flake`.
function M.describe(parsed)
  if parsed.kind == "path" then
    return "path:" .. parsed.location
  elseif parsed.kind == "git" then
    local out = parsed.url
    if parsed.ref and not isCommit(parsed.ref) then out = out .. "#" .. parsed.ref end
    return out
  end
  return parsed.url
end

-- Resolving and fetching -----------------------------------------------

--- The commit a git input points at right now.
-- A 40-hex `rev` is taken as given: no network, and no way to be wrong.
function M.rev(parsed)
  if parsed.kind ~= "git" then return nil end
  if isCommit(parsed.ref) then return parsed.ref end
  local ref = parsed.ref or "HEAD"
  local ok, out = sh("git ls-remote " .. q(parsed.location) .. " " .. q(ref))
  if not ok then
    return nil, string.format("cannot resolve %s at '%s': %s",
      parsed.location, ref, (out:gsub("%s+$", "")))
  end
  local sha = out:match("^(%x+)")
  if not sha then
    return nil, string.format("cannot resolve %s at '%s': no such branch, tag or commit",
      parsed.location, ref)
  end
  return sha
end

--- Digest of a directory tree: sorted relative paths, modes and content.
-- The same bytes digest the same whether they arrived by clone or by copy, and
-- `.git` is not part of the tree.
function M.digestTree(dir)
  local cmd = string.format(
    "cd %s && find . -type f -not -path './.git/*' -printf '%%m %%P\\n' | LC_ALL=C sort",
    q(dir))
  local ok, out = sh(cmd)
  if not ok then fail("cannot list %s: %s", dir, (out:gsub("%s+$", ""))) end
  local lines = {}
  for line in out:gmatch("[^\n]+") do
    local mode, rel = line:match("^(%d+) (.*)$")
    if rel then
      local content = readFile(dir .. "/" .. rel)
      if content == nil then fail("cannot read %s/%s", dir, rel) end
      lines[#lines + 1] = string.format("%s %s %s", mode, rel, Sha.hex(content))
    end
  end
  return "sha256:" .. Sha.hex(table.concat(lines, "\n"))
end

--- Where an input's tree lives in the cache.
function M.cacheRoot()
  local env = os.getenv("ARCH_LUA_INPUTS_DIR")
  if env and env ~= "" then return env end
  local xdg = os.getenv("XDG_CACHE_HOME")
  if xdg and xdg ~= "" then return xdg .. "/arch-lua/inputs" end
  local home = os.getenv("HOME")
  if home and home ~= "" then return home .. "/.cache/arch-lua/inputs" end
  return "/tmp/arch-lua-inputs"
end

local function keyFor(rev, digest)
  if rev then return rev end
  return (digest or "unknown"):gsub("^sha256:", ""):sub(1, 16)
end

function M.storePath(cache, name, key)
  return string.format("%s/%s/%s", cache, name, key)
end

--- Check out one input into `dest`. Returns ok | nil, err.
function M.fetch(parsed, rev, dest)
  if not M.fetchable(parsed) then
    return nil, string.format(
      "input '%s' is not fetchable (%s): it is pinned by its specification only",
      parsed.name, parsed.url)
  end
  local tmp = dest .. ".tmp"
  os.execute("rm -rf " .. q(tmp))
  local dir = tmp:match("^(.*)/[^/]*$")
  if dir then os.execute("mkdir -p " .. q(dir)) end

  if parsed.kind == "path" then
    local src = parsed.location
    if src:sub(1, 1) ~= "/" then
      src = (parsed.root or ".") .. "/" .. src
    end
    if not isDir(src) then
      return nil, string.format("input '%s': %s is not a directory", parsed.name, src)
    end
    os.execute("mkdir -p " .. q(tmp))
    local ok, out = sh(string.format("cd %s && tar -cf - --exclude=.git . | (cd %s && tar -xf -)",
      q(src), q(tmp)))
    if not ok then
      os.execute("rm -rf " .. q(tmp))
      return nil, string.format("input '%s': cannot copy %s: %s", parsed.name, src,
        (out:gsub("%s+$", "")))
    end
  else
    local ok, out = sh(string.format("git clone --quiet --no-checkout -- %s %s",
      q(parsed.location), q(tmp)))
    if not ok then
      os.execute("rm -rf " .. q(tmp))
      return nil, string.format("input '%s': cannot clone %s: %s", parsed.name,
        parsed.location, (out:gsub("%s+$", "")))
    end
    ok, out = sh(string.format("git -C %s checkout --quiet %s", q(tmp), q(rev)))
    if not ok then
      os.execute("rm -rf " .. q(tmp))
      return nil, string.format("input '%s': cannot check out %s: %s", parsed.name,
        tostring(rev), (out:gsub("%s+$", "")))
    end
    os.execute("rm -rf " .. q(tmp .. "/.git"))
  end

  os.execute("rm -rf " .. q(dest))
  local ok, out = os.rename(tmp, dest)
  if not ok then
    os.execute("rm -rf " .. q(tmp))
    return nil, string.format("input '%s': cannot move the tree into place (%s): %s",
      parsed.name, dest, tostring(out))
  end
  return true
end

-- A lock-aware view of the inputs -----------------------------------------
--
-- `M.resolver` is what the rest of the program talks to. It answers one
-- question -- "where is input NAME's tree?" -- and it answers it the same way
-- for `plan`, `apply` and `flake`: from the cache if the pinned bytes are
-- there, otherwise by fetching at the pinned commit and refusing the result if
-- the digest does not match what the lock recorded.

local Resolver = {}
Resolver.__index = Resolver

--- opts = { root, inputs, lock, cache, overrides }
function M.resolver(opts)
  local self = setmetatable({
    root = opts.root,
    inputs = opts.inputs or {},
    lock = opts.lock,
    cache = opts.cache or M.cacheRoot(),
    overrides = opts.overrides or {},
    parsed = {},
    notes = {},
    fetched = {},
    resolvedNow = {},
  }, Resolver)

  for name, spec in pairs(self.inputs) do
    self.parsed[name] = M.parse(name, spec, self.root)
  end
  for name, spec in pairs(self.overrides) do
    self.parsed[name] = M.parse(name, spec, self.root)
  end
  return self
end

function Resolver:names()
  local out = {}
  for name in pairs(self.parsed) do out[#out + 1] = name end
  table.sort(out)
  return out
end

function Resolver:spec(name) return self.parsed[name] end

function Resolver:overridden(name)
  return self.overrides[name] ~= nil
end

--- The `resolved` entry the lock holds for this input, if it still applies.
function Resolver:pinned(name)
  if self:overridden(name) then return nil end
  local inputs = self.lock and self.lock.inputs or {}
  local entry = inputs[name]
  if not entry then return nil end
  local parsed = self.parsed[name]
  if not parsed then return nil end
  -- a spec that has moved makes any recorded resolution meaningless
  if entry.digest ~= require("lib.lock").digest(parsed.raw) then return nil end
  return entry.resolved
end

--- What this run knows about NAME: the lock's pin, or what an override
-- fetched. This is what a manifest records, so an overridden apply still says
-- which bytes it used.
function Resolver:current(name)
  local pinned = self:pinned(name)
  if pinned then return pinned end
  return self.resolvedNow[name]
end

--- Fetch and record one input. Returns resolved | nil, err.
-- `opts.update` ignores what the lock says and re-resolves the ref.
function Resolver:resolve(name, opts)
  opts = opts or {}
  local parsed = self.parsed[name]
  if not parsed then return nil, string.format("no input named '%s'", tostring(name)) end
  if not M.fetchable(parsed) then
    return nil, string.format(
      "input '%s' is not fetchable (%s): nothing to resolve, it is pinned by its "
      .. "specification only", name, parsed.url)
  end

  local pinned = (not opts.update) and self:pinned(name) or nil
  local rev = parsed.kind == "git" and (pinned and pinned.rev or nil) or nil
  if parsed.kind == "git" and not rev then
    local err
    rev, err = M.rev(parsed)
    if not rev then return nil, err end
  end

  -- A git input is keyed by its commit; a copied directory by its own digest,
  -- which is only known after copying it.
  local known = keyFor(rev, pinned and pinned.sha256)
  local dest = M.storePath(self.cache, name, known)
  if isDir(dest) then
    local ok, digest = pcall(M.digestTree, dest)
    if ok and (not pinned or not pinned.sha256 or digest == pinned.sha256) then
      self.fetched[name] = dest
      local resolved = { kind = parsed.kind, rev = rev, sha256 = digest, dir = dest,
        url = parsed.location or parsed.url, cached = true }
      self.resolvedNow[name] = resolved
      return resolved
    end
    os.execute("rm -rf " .. q(dest))
  end

  local staging = M.storePath(self.cache, name,
    string.format(".staging-%d-%d", os.time(), math.random(1000000)))
  local ok, err = M.fetch(parsed, rev, staging)
  if not ok then return nil, err end
  local digest = M.digestTree(staging)

  -- the whole point: the bytes must be the bytes that were pinned
  if pinned and pinned.sha256 and digest ~= pinned.sha256 then
    os.execute("rm -rf " .. q(staging))
    local fix = parsed.kind == "path"
      and "run `arch-lua lock` (a directory has no ref to update; locking re-pins it)"
      or string.format("run `arch-lua lock --update=%s`", name)
    return nil, string.format(
      "input '%s': %s now yields %s, but arch-lua.lock records %s\n"
      .. "  the source moved under the pin; %s",
      name, M.describe(parsed), digest, pinned.sha256, fix)
  end

  local finalKey = keyFor(rev, digest)
  local final = M.storePath(self.cache, name, finalKey)
  if final ~= staging then
    os.execute("rm -rf " .. q(final))
    local moved = os.rename(staging, final)
    if not moved then
      os.execute("rm -rf " .. q(staging))
      return nil, string.format("input '%s': cannot move the tree into %s", name, final)
    end
  end
  self.fetched[name] = final
  local resolved = { kind = parsed.kind, rev = rev, sha256 = digest, dir = final,
    url = parsed.location or parsed.url, cached = false }
  self.resolvedNow[name] = resolved
  return resolved
end

--- The directory of one input's tree, fetching it if it is not cached yet.
-- Returns dir | nil, err.
function Resolver:tree(name)
  local parsed = self.parsed[name]
  if not parsed then
    local known = self:names()
    local hint = #known > 0 and ("\n  declared inputs: " .. table.concat(known, ", ")) or ""
    return nil, string.format("import 'input:%s/...': no input named '%s'%s",
      tostring(name), tostring(name), hint)
  end
  if not M.fetchable(parsed) then
    return nil, string.format(
      "import 'input:%s/...': '%s' is not fetchable (%s), so it has no tree to import from",
      name, name, parsed.url)
  end
  local resolved, err = self:resolve(name, {})
  if not resolved then return nil, err end
  return resolved.dir
end

--- Absolute path -> "input:NAME/relative/path", when it belongs to one.
function Resolver:nameFor(abs)
  for name, dir in pairs(self.fetched) do
    local prefix = dir .. "/"
    if abs:sub(1, #prefix) == prefix then
      return name, abs:sub(#prefix + 1)
    end
  end
  return nil
end

--- A `resolved` table for the lock, from what this resolver fetched.
-- `update` is true (re-resolve every ref) or a set of names.
function Resolver:record(update)
  local out = {}
  for name in pairs(self.parsed) do
    local parsed = self.parsed[name]
    if self:overridden(name) then
      -- an override is for this run only: keep whatever the lock already said
      local entry = self.lock and self.lock.inputs and self.lock.inputs[name] or nil
      if entry and entry.resolved then out[name] = entry.resolved end
    elseif M.fetchable(parsed) then
      -- A copied directory has no upstream ref: `lock` re-pins what is there
      -- now, because that is the only thing it *can* mean. A git input keeps
      -- its commit until someone says `--update`.
      local wantUpdate = update == true or (type(update) == "table" and update[name] == true)
        or parsed.kind == "path"
      local resolved = self:resolve(name, { update = wantUpdate })
      if resolved then
        out[name] = {
          kind = resolved.kind,
          rev = resolved.rev,
          sha256 = resolved.sha256,
          url = resolved.url,
        }
      end
    end
  end
  return out
end

--- Is each input's tree in the cache? { name -> true|false }. Never fetches.
function M.cached(lock, root, inputs)
  local cache = M.cacheRoot()
  local out = {}
  for name, spec in pairs(inputs or {}) do
    local parsed = M.parse(name, spec, root)
    local entry = lock and lock.inputs and lock.inputs[name] or nil
    if not M.fetchable(parsed) then
      out[name] = nil
    elseif entry and entry.resolved then
      local key = keyFor(entry.resolved.rev, entry.resolved.sha256)
      out[name] = isDir(M.storePath(cache, name, key))
    else
      out[name] = false
    end
  end
  return out
end

M.isCommit = isCommit

return M
