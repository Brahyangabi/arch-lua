-- lib/backends/users.lua -- accounts and groups.
--
-- Deliberately conservative:
--   * groups are added, never pruned (removing a group can orphan files)
--   * a user's supplementary groups are added, never removed
--   * a password is only ever touched when `hashedPasswordFile` is declared,
--     and that needs the secrets backend (roadmap), so for now it is reported
--     as blocked instead of silently skipped
--
-- Detection reads <root>/etc/passwd and <root>/etc/group directly, so the same
-- code works against a fake root in tests.

local Tools = require("lib.tools")
local U = require("lib.util")

local M = {}

M.name = "users"
M.priority = 35

local function parseColonFile(content)
  local out = {}
  if not content then return out end
  for line in content:gmatch("[^\n]+") do
    if line:sub(1, 1) ~= "#" then
      local fields = {}
      for f in (line .. ":"):gmatch("([^:]*):") do fields[#fields + 1] = f end
      if fields[1] and fields[1] ~= "" then out[fields[1]] = fields end
    end
  end
  return out
end

function M.detect(ctx)
  local passwd = parseColonFile(Tools.readFile(ctx, "/etc/passwd"))
  local group = parseColonFile(Tools.readFile(ctx, "/etc/group"))
  local memberships = {}  -- user -> set of group names

  local function addMembership(user, name)
    memberships[user] = memberships[user] or {}
    memberships[user][name] = true
  end

  for name, fields in pairs(group) do
    for member in (fields[4] or ""):gmatch("[^,]+") do
      addMembership(member, name)
    end
  end
  -- a user's primary group counts as membership too
  local gidToName = {}
  for name, fields in pairs(group) do gidToName[fields[3]] = name end
  for user, fields in pairs(passwd) do
    local primary = gidToName[fields[4]]
    if primary then addMembership(user, primary) end
  end

  return {
    passwd = passwd,
    groups = group,
    memberships = memberships,
  }
end

function M.plan(ctx, manifest, state, opts)
  local actions = {}
  local declaredGroups = manifest.users.groups or {}
  local declaredUsers = manifest.users.users or {}

  for _, name in ipairs(U.sortedKeys(declaredGroups)) do
    if not state.groups[name] then
      actions[#actions + 1] = {
        backend = "users", op = "groupadd", priority = 30, group = name,
        command = "groupadd " .. name,
      }
    end
  end

  for _, name in ipairs(U.sortedKeys(declaredUsers)) do
    local spec = declaredUsers[name]
    if type(spec) ~= "table" then
      Tools.warn(ctx, "users.users.%s must be a table; skipped", name)
    else
      local current = state.passwd[name]
      if not current then
        local groups = {}
        for _, g in ipairs(spec.groups or {}) do groups[#groups + 1] = g end
        actions[#actions + 1] = {
          backend = "users", op = "useradd", priority = 35,
          user = name, spec = spec, groups = groups,
          command = "useradd -m " .. name,
        }
        -- membership of the groups we just declared arrives with useradd
        state.memberships[name] = {}
        for _, g in ipairs(groups) do state.memberships[name][g] = true end
      else
        local want = spec.groups or {}
        local missing = {}
        for _, g in ipairs(want) do
          if not (state.memberships[name] and state.memberships[name][g]) then
            missing[#missing + 1] = g
          end
        end
        if #missing > 0 then
          actions[#actions + 1] = {
            backend = "users", op = "usermod-groups", priority = 36,
            user = name, groups = missing,
            command = "usermod -aG " .. table.concat(missing, ",") .. " " .. name,
          }
        end
        local wantShell = spec.shell
        if wantShell and current[7] ~= wantShell then
          actions[#actions + 1] = {
            backend = "users", op = "usermod-shell", priority = 37,
            user = name, shell = wantShell,
            command = "usermod -s " .. wantShell .. " " .. name,
          }
        end
      end

      if spec.hashedPasswordFile then
        actions[#actions + 1] = {
          backend = "users", op = "password", priority = 38,
          user = name, file = spec.hashedPasswordFile, blocked = true,
          reason = "the secrets backend (age/sops) is not implemented yet",
        }
      end
    end
  end

  return actions
end

function M.apply(ctx, action, opts)
  if action.op == "groupadd" then
    local ok, out = Tools.run(ctx, Tools.command(ctx, "groupadd", { action.group }))
    if not ok then return false, "groupadd " .. action.group .. " failed: " .. out end
    return true, "added group " .. action.group
  elseif action.op == "useradd" then
    local args = { "-m" }
    if action.spec.shell then
      args[#args + 1] = "-s"; args[#args + 1] = action.spec.shell
    end
    if action.spec.comment then
      args[#args + 1] = "-c"; args[#args + 1] = action.spec.comment
    end
    if #action.groups > 0 then
      args[#args + 1] = "-G"; args[#args + 1] = table.concat(action.groups, ",")
    end
    if action.spec.isSystemUser then args[#args + 1] = "-r" end
    args[#args + 1] = action.user
    local ok, out = Tools.run(ctx, Tools.command(ctx, "useradd", args))
    if not ok then return false, "useradd " .. action.user .. " failed: " .. out end
    return true, "added user " .. action.user
  elseif action.op == "usermod-groups" then
    local ok, out = Tools.run(ctx, Tools.command(ctx, "usermod",
      { "-aG", table.concat(action.groups, ","), action.user }))
    if not ok then return false, "usermod failed: " .. out end
    return true, "added " .. action.user .. " to " .. table.concat(action.groups, ",")
  elseif action.op == "usermod-shell" then
    local ok, out = Tools.run(ctx, Tools.command(ctx, "usermod",
      { "-s", action.shell, action.user }))
    if not ok then return false, "usermod -s failed: " .. out end
    return true, "shell for " .. action.user .. " set to " .. action.shell
  elseif action.op == "password" then
    return false, "passwords need the secrets backend, which is not implemented yet"
  end
  return false, "unknown users action: " .. tostring(action.op)
end

return M
