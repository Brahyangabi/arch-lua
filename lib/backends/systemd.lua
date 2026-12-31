-- lib/backends/systemd.lua -- which units should be enabled.
--
-- Unit *files* are still the user's business (Arch ships them). This backend
-- only converges enablement, which is the part that drifts silently.
--
-- Against a fake root, `systemctl --root=DIR is-enabled/enable` is used, which
-- is an offline operation and needs no running systemd -- that is what makes
-- this testable.

local Tools = require("lib.tools")
local U = require("lib.util")

local M = {}

M.name = "systemd"
M.priority = 60

local function systemctlArgs(ctx, rest)
  local args = {}
  if not Tools.isRealRoot(ctx) then
    args[#args + 1] = "--root=" .. ctx.rootDir
  end
  for _, a in ipairs(rest) do args[#args + 1] = a end
  return args
end

local function isEnabled(ctx, unit)
  local ok, out = Tools.query(ctx, Tools.command(ctx, "systemctl",
    systemctlArgs(ctx, { "is-enabled", unit })))
  if not ok then return false end
  return out:match("enabled") ~= nil
end

function M.detect(ctx, manifest)
  local state = { services = {} }
  -- A directory with no /etc/systemd is not a system: enabling units there
  -- would fail at every turn, so say so once and plan nothing.
  if not Tools.isRealRoot(ctx) and not Tools.dirExists(ctx, "/etc/systemd") then
    state.unavailable = string.format("no /etc/systemd in %s", tostring(ctx.rootDir))
    return state
  end
  for unit in pairs(manifest.systemd.services or {}) do
    state.services[unit] = isEnabled(ctx, unit)
  end
  return state
end

function M.plan(ctx, manifest, state, opts)
  local actions = {}
  if state.unavailable then
    Tools.warn(ctx, "unit state unknown (%s); enablement is not planned", state.unavailable)
    return actions
  end
  local services = manifest.systemd.services or {}
  for _, unit in ipairs(U.sortedKeys(services)) do
    local spec = services[unit] or {}
    local want = spec.enable
    if want == nil then want = true end
    local have = state.services[unit]
    if want and not have then
      actions[#actions + 1] = {
        backend = "systemd", op = "enable", priority = 60, unit = unit,
        command = "systemctl enable " .. unit,
      }
    elseif (not want) and have then
      actions[#actions + 1] = {
        backend = "systemd", op = "disable", priority = 61, unit = unit,
        command = "systemctl disable " .. unit,
      }
    end
  end
  -- `systemctl --root=DIR daemon-reload` is rejected by systemd itself, and a
  -- target root has no manager to reload anyway.
  if #actions > 0 and Tools.isRealRoot(ctx) then
    table.insert(actions, 1, {
      backend = "systemd", op = "daemon-reload", priority = 59,
      command = "systemctl daemon-reload",
    })
  end
  return actions
end

function M.apply(ctx, action, opts)
  if action.op == "daemon-reload" then
    local ok, out = Tools.run(ctx, Tools.command(ctx, "systemctl",
      systemctlArgs(ctx, { "daemon-reload" })))
    if not ok then return false, "daemon-reload failed: " .. out end
    return true, "systemd reloaded"
  elseif action.op == "enable" then
    local ok, out = Tools.run(ctx, Tools.command(ctx, "systemctl",
      systemctlArgs(ctx, { "enable", action.unit })))
    if not ok then return false, "enable " .. action.unit .. " failed: " .. out end
    return true, "enabled " .. action.unit
  elseif action.op == "disable" then
    local ok, out = Tools.run(ctx, Tools.command(ctx, "systemctl",
      systemctlArgs(ctx, { "disable", action.unit })))
    if not ok then return false, "disable " .. action.unit .. " failed: " .. out end
    return true, "disabled " .. action.unit
  end
  return false, "unknown systemd action: " .. tostring(action.op)
end

return M
