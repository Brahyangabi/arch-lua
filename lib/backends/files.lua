-- lib/backends/files.lua -- managed /etc files.
--
-- Writes are atomic (temp + rename), every overwrite is backed up first, and a
-- file that was managed in a previous generation but is no longer declared is
-- removed *only* if nobody edited it by hand. That last rule is the difference
-- between declarative and destructive.

local Sha = require("lib.sha256")
local Tools = require("lib.tools")

local M = {}

M.name = "files"
M.priority = 50

function M.detect(ctx, manifest)
  local state = {}
  for _, f in ipairs(manifest.files or {}) do
    local content = Tools.readFile(ctx, f.path)
    state[f.path] = {
      exists = content ~= nil,
      sha256 = content and Sha.hex(content) or nil,
      meta = content and Tools.stat(ctx, f.path) or nil,
    }
  end
  return state
end

--- plan(ctx, manifest, current, opts) where opts.previous is the manifest of
-- the last applied generation (may be nil).
function M.plan(ctx, manifest, current, opts)
  local actions = {}
  local canChown = Tools.canChown(ctx)
  local desired = {}

  for _, f in ipairs(manifest.files or {}) do
    desired[f.path] = true
    local cur = current[f.path]
    if not cur.exists then
      actions[#actions + 1] = {
        backend = "files", op = "write", priority = 50,
        reason = "create", file = f,
      }
    elseif cur.sha256 ~= f.sha256 then
      actions[#actions + 1] = {
        backend = "files", op = "write", priority = 50,
        reason = "update", file = f, backup = true,
      }
    else
      if cur.meta and cur.meta.mode ~= f.mode then
        actions[#actions + 1] = {
          backend = "files", op = "mode", priority = 51,
          file = f, from = cur.meta.mode,
        }
      end
      if canChown and cur.meta
         and (cur.meta.owner ~= f.owner or cur.meta.group ~= f.group) then
        actions[#actions + 1] = {
          backend = "files", op = "owner", priority = 51,
          file = f, from = cur.meta.owner .. ":" .. cur.meta.group,
        }
      end
    end
  end

  -- files that used to be managed and are not anymore
  local previous = opts and opts.previous
  if previous then
    for _, pf in ipairs(previous.files or {}) do
      if not desired[pf.path] then
        local content = Tools.readFile(ctx, pf.path)
        if content then
          if Sha.hex(content) == pf.sha256 then
            actions[#actions + 1] = {
              backend = "files", op = "remove", priority = 95,
              file = pf, reason = "no longer declared",
            }
          else
            Tools.warn(ctx,
              "%s is no longer declared but was edited by hand; leaving it in place",
              pf.path)
          end
        end
      end
    end
  end

  return actions
end

local function backup(ctx, file, backupDir, previousContent)
  if not backupDir then return true end
  local dest = backupDir .. file.path
  local ok, err = Tools.writeAbs(dest, previousContent)
  if not ok then return false, "backup of " .. file.path .. " failed: " .. tostring(err) end
  return true
end

function M.apply(ctx, action, opts)
  opts = opts or {}
  local f = action.file

  if action.op == "write" then
    local existing = Tools.readFile(ctx, f.path)
    if existing and action.backup then
      local ok, err = backup(ctx, f, opts.backupDir, existing)
      if not ok then return false, err end
    end
    local ok, err = Tools.writeFile(ctx, f.path, f.text, f.mode)
    if not ok then return false, tostring(err) end
    if Tools.canChown(ctx) then
      local okChown, out = Tools.run(ctx, Tools.command(ctx, "chown",
        { f.owner .. ":" .. f.group, Tools.path(ctx, f.path) }))
      if not okChown then return false, "chown failed: " .. out end
    end
    return true, (action.reason == "create" and "created " or "updated ") .. f.path
  elseif action.op == "mode" then
    local ok, out = Tools.run(ctx, Tools.command(ctx, "chmod",
      { f.mode, Tools.path(ctx, f.path) }))
    if not ok then return false, "chmod failed: " .. out end
    return true, "chmod " .. f.mode .. " " .. f.path
  elseif action.op == "owner" then
    local ok, out = Tools.run(ctx, Tools.command(ctx, "chown",
      { f.owner .. ":" .. f.group, Tools.path(ctx, f.path) }))
    if not ok then return false, "chown failed: " .. out end
    return true, "chown " .. f.owner .. ":" .. f.group .. " " .. f.path
  elseif action.op == "remove" then
    local existing = Tools.readFile(ctx, f.path)
    if existing then
      local ok, err = backup(ctx, f, opts.backupDir, existing)
      if not ok then return false, err end
    end
    local ok = Tools.removeFile(ctx, f.path)
    if not ok then return false, "could not remove " .. f.path end
    return true, "removed " .. f.path
  end
  return false, "unknown files action: " .. tostring(action.op)
end

return M
