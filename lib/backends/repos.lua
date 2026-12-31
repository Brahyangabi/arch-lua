-- lib/backends/repos.lua -- extra pacman repositories.
--
-- A profile that installs `noctalia` on Arch is really a profile that needs
-- chaotic-aur. Leaving that dependency implicit means the failure shows up as
-- `pacman -S` refusing a package name, halfway through an apply, with the
-- mirror reasons buried in pacman's output. Declaring the repo moves that
-- dependency into the config, where `plan` can show it and `apply` can satisfy
-- it before anything tries to install from it.
--
-- What this backend deliberately does *not* do:
--   * rewrite /etc/pacman.conf wholesale. The file holds choices this repo
--     knows nothing about (IgnorePkg, ParallelDownloads, other repos). Only a
--     marked block, named after the repo, is inserted or removed.
--   * add a repo stanza when the key it needs is not trusted. A trust level
--     this backend cannot establish is a reason to stop, not to write a config
--     that makes every later `pacman -Syu` fail signature checks.
--
-- Ordering: keys (6) before the stanza (7), and both before pacman's sync (10),
-- which is what fetches the new database.

local Tools = require("lib.tools")

local M = {}

M.name = "repos"
M.priority = 5

local CONF = "/etc/pacman.conf"

local function esc(name)
  return (name:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"))
end

local function beginMarker(name) return "# arch-lua: begin " .. name end
local function endMarker(name) return "# arch-lua: end " .. name end

--- Is the repo section already in the file, whoever put it there?
local function hasStanza(text, name)
  return text:find("\n[ \t]*%[" .. esc(name) .. "%]") ~= nil
    or text:find("^[ \t]*%[" .. esc(name) .. "%]") ~= nil
end

local function hasBlock(text, name)
  return text:find(beginMarker(name), 1, true) ~= nil
end

--- The exact bytes this backend owns for one repo.
local function renderBlock(repo)
  local lines = {
    beginMarker(repo.name) .. " (managed by arch-lua; edits here are overwritten)",
  }
  if repo.origin then lines[#lines + 1] = "# declared in " .. repo.origin end
  lines[#lines + 1] = "[" .. repo.name .. "]"
  if repo.sigLevel then lines[#lines + 1] = "SigLevel = " .. repo.sigLevel end
  if repo.include then lines[#lines + 1] = "Include = " .. repo.include end
  for _, server in ipairs(repo.servers or {}) do
    lines[#lines + 1] = "Server = " .. server
  end
  lines[#lines + 1] = endMarker(repo.name)
  return table.concat(lines, "\n") .. "\n"
end

local function removeBlock(text, name)
  -- the marker text itself needs escaping: "arch-lua" has a dash, which is a
  -- lazy quantifier in a Lua pattern, and the begin line carries a trailing note
  local pattern = esc(beginMarker(name)) .. "[^\n]*\n.-" .. esc(endMarker(name)) .. "[^\n]*\n"
  local out, count = text:gsub(pattern, "")
  if count > 0 then out = out:gsub("\n\n\n+", "\n\n") end
  return out, count
end

--- pacman-key on a target root must look at that root's keyring, for the same
-- reason pacman's own database is redirected: the host's trust is not the
-- target's. Returns nil when the target has no keyring to inspect.
local function keyringArgs(ctx)
  if Tools.isRealRoot(ctx) then return {} end
  if not Tools.dirExists(ctx, "/etc/pacman.d/gnupg") then return nil end
  return { "--gpgdir", Tools.path(ctx, "/etc/pacman.d/gnupg") }
end

function M.detect(ctx, manifest)
  local state = {
    conf = Tools.readFile(ctx, CONF) or "",
    repos = {},
    keyringKnown = keyringArgs(ctx) ~= nil,
  }

  local gpg = keyringArgs(ctx)
  for _, repo in ipairs(manifest.repos or {}) do
    local st = {
      configured = hasStanza(state.conf, repo.name),
      managed = hasBlock(state.conf, repo.name),
      keys = {},
    }
    local fingerprints = repo.fingerprints or {}
    if #fingerprints == 0 then
      st.keysKnown = true
    elseif gpg == nil then
      st.keysKnown = false
    else
      st.keysKnown = true
      for _, fp in ipairs(fingerprints) do
        local args = {}
        for _, a in ipairs(gpg) do args[#args + 1] = a end
        args[#args + 1] = "--list-keys"
        args[#args + 1] = fp
        local ok = Tools.query(ctx, Tools.command(ctx, "pacman-key", args))
        st.keys[fp] = ok == true
      end
    end
    state.repos[repo.name] = st
  end
  return state
end

function M.plan(ctx, manifest, state, opts)
  opts = opts or {}
  local actions = {}
  local desired = {}

  for _, repo in ipairs(manifest.repos or {}) do
    desired[repo.name] = true
    local st = state.repos[repo.name]

    local missing = {}
    for _, fp in ipairs(repo.fingerprints or {}) do
      if st.keys[fp] == false then missing[#missing + 1] = fp end
    end
    if #missing > 0 then
      actions[#actions + 1] = {
        backend = "repos", op = "keys", priority = 6,
        repo = repo, fingerprints = missing, keyserver = repo.keyserver,
      }
    end

    if not st.configured and not st.keysKnown then
      -- no keyring to inspect: a rehearsal root, or a target whose pacman is
      -- not installed yet. Not knowing is not knowing it is untrusted, and a
      -- rehearsal that fails every time teaches nobody anything.
      Tools.warn(ctx,
        "%s: no pacman keyring under %s, so the repo stanza is not rehearsed",
        repo.name, tostring(ctx.rootDir))
    elseif not st.configured then
      local action = { backend = "repos", op = "conf", priority = 7, repo = repo }
      if #missing > 0 then
        -- an untrusted repo in pacman.conf breaks every later sync, including
        -- the ones this tool does not run, so the stanza waits for the key
        action.blocked = true
        action.reason = "the key is not trusted yet, so the stanza is not written"
      end
      actions[#actions + 1] = action
    elseif st.managed and st.keysKnown == false then
      Tools.warn(ctx, "%s: keyring state unknown, leaving the stanza alone", repo.name)
    end
  end

  -- A repo dropped from the profile: remove only the block this tool wrote.
  -- Somebody else's stanza in the same file is not ours to delete.
  local previous = opts.previous
  if previous and manifest.packages.prune then
    for _, old in ipairs(previous.repos or {}) do
      if not desired[old.name] then
        if hasBlock(state.conf, old.name) then
          actions[#actions + 1] = {
            backend = "repos", op = "unconf", priority = 96, repo = old,
          }
        else
          Tools.warn(ctx,
            "%s is no longer declared and was not written by arch-lua; leaving %s alone",
            old.name, CONF)
        end
      end
    end
  end

  return actions
end

function M.apply(ctx, action, opts)
  opts = opts or {}
  local backupDir = opts.backupDir

  if action.op == "keys" then
    local repo = action.repo
    local recv = { "--recv-key" }
    for _, fp in ipairs(action.fingerprints) do recv[#recv + 1] = fp end
    if repo.keyserver then
      recv[#recv + 1] = "--keyserver"
      recv[#recv + 1] = repo.keyserver
    end
    local gpg = keyringArgs(ctx) or {}
    local args = {}
    for _, a in ipairs(gpg) do args[#args + 1] = a end
    for _, a in ipairs(recv) do args[#args + 1] = a end

    local ok, out = Tools.run(ctx, Tools.command(ctx, "pacman-key", args))
    if not ok then
      return false, string.format(
        "could not import the %s key (%s): %s\n  the keyserver may be unreachable;" ..
        " fetch it by hand with `pacman-key --recv-key %s --keyserver %s` and re-run",
        repo.name, table.concat(action.fingerprints, " "),
        (out or ""):gsub("%s+$", ""), action.fingerprints[1], tostring(repo.keyserver))
    end

    local lsign = { "--lsign-key" }
    for _, fp in ipairs(action.fingerprints) do lsign[#lsign + 1] = fp end
    local localArgs = {}
    for _, a in ipairs(gpg) do localArgs[#localArgs + 1] = a end
    for _, a in ipairs(lsign) do localArgs[#localArgs + 1] = a end
    local okSign, outSign = Tools.run(ctx, Tools.command(ctx, "pacman-key", localArgs))
    if not okSign then
      return false, "could not sign the key locally: " .. (outSign or "")
    end
    return true, string.format("trusted %d %s key(s)", #action.fingerprints, repo.name)
  elseif action.op == "conf" then
    local existing = Tools.readFile(ctx, CONF) or ""
    if existing ~= "" and backupDir then
      local ok, err = Tools.writeAbs(backupDir .. CONF, existing)
      if not ok then return false, "backup of " .. CONF .. " failed: " .. tostring(err) end
    end
    local text = existing
    if text ~= "" and text:sub(-1) ~= "\n" then text = text .. "\n" end
    if text ~= "" and not text:match("\n\n$") then text = text .. "\n" end
    text = text .. renderBlock(action.repo)
    local ok, err = Tools.writeFile(ctx, CONF, text, "0644")
    if not ok then return false, tostring(err) end
    return true, "added [" .. action.repo.name .. "] to " .. CONF
  elseif action.op == "unconf" then
    local existing = Tools.readFile(ctx, CONF)
    if not existing then return true, CONF .. " is gone; nothing to remove" end
    local text, count = removeBlock(existing, action.repo.name)
    if count == 0 then return true, "[" .. action.repo.name .. "] was already gone" end
    if backupDir then
      local ok, err = Tools.writeAbs(backupDir .. CONF, existing)
      if not ok then return false, "backup of " .. CONF .. " failed: " .. tostring(err) end
    end
    local ok, err = Tools.writeFile(ctx, CONF, text, "0644")
    if not ok then return false, tostring(err) end
    return true, "removed [" .. action.repo.name .. "] from " .. CONF
  end
  return false, "unknown repos action: " .. tostring(action.op)
end

--- The stanza a user would paste by hand, for `check` and for docs.
function M.stanza(repo)
  return renderBlock(repo)
end

return M
