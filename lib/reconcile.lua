-- lib/reconcile.lua -- diff the desired manifest against the running system.
--
-- Each backend answers two questions: "what is the state?" (read-only) and
-- "what actions would close the gap?". This module runs the backends in a
-- fixed order, sorts every action by priority and hands the result to
-- lib/apply.lua. Nothing here mutates anything.

local U = require("lib.util")
local Tools = require("lib.tools")

local M = {}

M.ORDER = { "repos", "pacman", "users", "files", "systemd" }

local backends = {
  repos = require("lib.backends.repos"),
  pacman = require("lib.backends.pacman"),
  users = require("lib.backends.users"),
  files = require("lib.backends.files"),
  systemd = require("lib.backends.systemd"),
}

function M.backend(name)
  return backends[name]
end

--- Build the transaction plan.
-- opts.previous = manifest of the last complete generation (may be nil)
-- opts.noRemove, opts.noUpgrade = command-line overrides
function M.plan(ctx, manifest, opts)
  opts = opts or {}
  local plan = { actions = {}, state = {} }
  local seq = 0

  for _, name in ipairs(M.ORDER) do
    local b = backends[name]
    local state = b.detect(ctx, manifest)
    plan.state[name] = state
    local actions = b.plan(ctx, manifest, state, opts) or {}
    for _, a in ipairs(actions) do
      seq = seq + 1
      a.seq = seq
      a.backend = a.backend or name
      plan.actions[#plan.actions + 1] = a
    end
  end

  table.sort(plan.actions, function(a, b)
    if a.priority ~= b.priority then return a.priority < b.priority end
    return a.seq < b.seq
  end)

  return plan
end

local function listSome(packages, limit)
  limit = limit or 4
  if #packages <= limit then return table.concat(packages, ", ") end
  return table.concat(packages, ", ", 1, limit) ..
    string.format(", ... (%d more)", #packages - limit)
end

--- One line per action, for the human-readable plan.
function M.describe(action)
  local op = action.op
  if action.backend == "repos" then
    if op == "conf" then
      return string.format("add [%s] to /etc/pacman.conf", action.repo.name)
    end
    if op == "keys" then
      return string.format("import and trust %d key(s) for %s: %s",
        #action.fingerprints, action.repo.name, table.concat(action.fingerprints, ", "))
    end
    if op == "unconf" then
      return string.format("remove [%s] from /etc/pacman.conf (no longer declared)",
        action.repo.name)
    end
  elseif action.backend == "pacman" then
    if op == "sync" then
      local text = "upgrade system (" .. (action.command or "pacman -Syu --noconfirm") .. ")"
      if action.reason then text = text .. " -- " .. action.reason end
      return text
    end
    if op == "asexplicit" then
      return string.format("mark %d package(s) explicitly installed: %s",
        #action.packages, listSome(action.packages))
    end
    if op == "install" then
      return string.format("install %d package(s): %s", #action.packages, listSome(action.packages))
    end
    if op == "aur" then
      return string.format("build %d AUR package(s) with %s: %s",
        #action.packages, action.helper, listSome(action.packages))
    end
    if op == "remove" then
      return string.format("remove %d package(s): %s", #action.packages, listSome(action.packages))
    end
  elseif action.backend == "files" then
    local f = action.file
    if op == "write" then
      return string.format("%s %s (%s)", action.reason == "create" and "create" or "update",
        f.path, U.humanBytes(f.bytes))
    end
    if op == "mode" then return string.format("chmod %s %s (was %s)", f.mode, f.path, action.from) end
    if op == "owner" then
      return string.format("chown %s:%s %s (was %s)", f.owner, f.group, f.path, action.from)
    end
    if op == "remove" then return "remove " .. f.path .. " (no longer declared)" end
  elseif action.backend == "users" then
    if op == "groupadd" then return "add group " .. action.group end
    if op == "useradd" then return "add user " .. action.user end
    if op == "usermod-groups" then
      return "add " .. action.user .. " to " .. table.concat(action.groups, ",")
    end
    if op == "usermod-shell" then
      return "set shell of " .. action.user .. " to " .. action.shell
    end
    if op == "password" then
      return string.format("set password for %s (blocked: %s)", action.user, action.reason)
    end
  elseif action.backend == "systemd" then
    if op == "daemon-reload" then return "systemd daemon-reload" end
    if op == "enable" then return "enable unit " .. action.unit end
    if op == "disable" then return "disable unit " .. action.unit end
  end
  return string.format("%s.%s", tostring(action.backend), tostring(op))
end

--- Group actions by backend for display, preserving execution order.
function M.group(plan)
  local groups, index = {}, {}
  for _, a in ipairs(plan.actions) do
    local name = a.backend
    if not index[name] then
      index[name] = #groups + 1
      groups[index[name]] = { backend = name, actions = {} }
    end
    table.insert(groups[index[name]].actions, a)
  end
  return groups
end

--- Execute a plan. Returns a report; never raises for a failed action.
function M.execute(ctx, plan, opts)
  opts = opts or {}
  local report = { applied = {}, failed = {}, ok = true }
  for _, action in ipairs(plan.actions) do
    if action.blocked then
      report.ok = false
      report.failed[#report.failed + 1] = { action = action, err = action.reason or "blocked" }
    else
      local b = backends[action.backend]
      local ok, message = b.apply(ctx, action, opts)
      if ok then
        report.applied[#report.applied + 1] = { action = action, message = message }
        ctx.log("  ok: " .. tostring(message))
      else
        report.ok = false
        report.failed[#report.failed + 1] = { action = action, err = tostring(message) }
        ctx.log("  FAILED: " .. tostring(message))
      end
    end
  end
  return report
end

M.warnings = Tools.warnings

return M
