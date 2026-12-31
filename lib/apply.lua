-- lib/apply.lua -- the transaction: lock, execute, record a generation.
--
-- Safety model:
--   * a lock in /run/arch-lua stops two applies at once (mkdir is atomic)
--   * the plan is printed before anything runs; `--yes` skips the prompt
--   * every action is independent, so a failure is reported and the rest still
--     runs -- a generation records exactly what happened, including failures
--   * the generation is only marked complete when every action succeeded, and
--     only complete generations are used as the baseline for the next diff

local U = require("lib.util")
local Tools = require("lib.tools")
local Reconcile = require("lib.reconcile")
local Generations = require("lib.generations")
local Machine = require("lib.machine")
local Pacman = require("lib.backends.pacman")

local M = {}

local function pid()
  -- $PPID inside the popen shell is this Lua process
  local pipe = io.popen("echo $PPID")
  if not pipe then return "?" end
  local out = pipe:read("a") or ""
  pipe:close()
  return (out:gsub("%s+", ""))
end

--- Is `p` a live pid we should respect? `kill -0` alone is not enough: it
-- fails with EPERM for processes owned by other users (root, in practice), and
-- a lock held by a root-owned apply is exactly the one we must not break.
local function pidAlive(p)
  if not p:match("^%d+$") then return false end
  if os.execute("kill -0 " .. p .. " 2>/dev/null") == true then return true end
  local pipe = io.popen("ps -p " .. p .. " >/dev/null 2>&1 && echo yes")
  if not pipe then return false end
  local out = pipe:read("a") or ""
  pipe:close()
  return out:match("yes") ~= nil
end

--- Take the run lock. Returns ok, err.
function M.acquireLock(ctx, runDir)
  local dir = Tools.path(ctx, runDir)
  local ok, err = Tools.mkdirAbs(dir)
  if not ok then return false, err end

  local lockDir = dir .. "/lock"
  local made, _, code = os.execute("mkdir " .. U.shellQuote(lockDir) .. " 2>/dev/null")
  if code ~= 0 then
    local holder = Tools.readFile(ctx, runDir .. "/lock/pid") or "?"
    holder = (holder:gsub("%s+$", ""))
    if pidAlive(holder) then
      return false, string.format(
        "another arch-lua is running (pid %s); lock is %s", holder, lockDir)
    end
    Tools.warn(ctx, "breaking a stale lock (pid %s is gone)", holder)
    os.execute("rm -rf " .. U.shellQuote(lockDir))
    os.execute("mkdir " .. U.shellQuote(lockDir))
  end

  local f = io.open(lockDir .. "/pid", "w")
  if f then
    f:write(pid(), "\n")
    f:close()
  end
  return true
end

function M.releaseLock(ctx, runDir)
  local dir = Tools.path(ctx, runDir)
  os.execute("rm -rf " .. U.shellQuote(dir .. "/lock"))
end

--- Build the plan, using the last complete generation as the baseline.
function M.planFor(ctx, manifest, opts)
  opts = opts or {}
  local stateDir = manifest.settings.stateDir
  local previous = Generations.latest(ctx, stateDir, true)
  local planOpts = {
    previous = previous and previous.manifest or nil,
    noRemove = opts.noRemove,
    noUpgrade = opts.noUpgrade,
  }
  local plan = Reconcile.plan(ctx, manifest, planOpts)
  plan.previousGeneration = previous and previous.generation or nil
  return plan
end

local function actionRecord(action, ok, message)
  local record = {
    backend = action.backend,
    op = action.op,
    description = Reconcile.describe(action),
    ok = ok,
    message = message,
  }
  -- Structured detail, so `rollback` can act on what happened instead of
  -- re-reading the English sentence in `message`. Generations written before
  -- this existed simply lack the fields, and rollback says so rather than
  -- guessing.
  if action.file then
    record.path = action.file.path
    record.created = (action.op == "write" and action.reason == "create") or false
  end
  if action.packages then record.packages = action.packages end
  if action.unit then record.unit = action.unit end
  if type(action.user) == "string" then record.user = action.user end
  if type(action.group) == "string" then record.group = action.group end
  return record
end

--- Execute a plan and record it as a generation.
-- opts = { backupDir (optional), force, allowRemove }
-- Returns a report table.
function M.transaction(ctx, manifest, manifestHash, plan, opts)
  opts = opts or {}
  local stateDir = manifest.settings.stateDir
  local runDir = manifest.settings.runDir

  local generation = Generations.nextNumber(ctx, stateDir)
  local backupDir = Tools.path(ctx, string.format("%s/backups/%04d", stateDir, generation))
  local allowRemove = manifest.packages.prune and not opts.noRemove

  local execReport = Reconcile.execute(ctx, plan, {
    backupDir = backupDir,
    allowRemove = allowRemove,
    overwrite = opts.overwrite,
  })

  local records = {}
  for _, r in ipairs(execReport.applied) do
    records[#records + 1] = actionRecord(r.action, true, r.message)
  end
  for _, r in ipairs(execReport.failed) do
    records[#records + 1] = actionRecord(r.action, false, r.err)
  end

  local backups = {}
  for _, a in ipairs(plan.actions) do
    if a.backend == "files" and (a.op == "remove" or a.backup) then
      backups[#backups + 1] = a.file.path
    end
  end
  table.sort(backups)

  local gen = {
    host = manifest.host,
    createdAt = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    complete = execReport.ok,
    manifestHash = manifestHash,
    actions = records,
    backups = backups,
    versions = Pacman.versions(ctx) or {},
    manifest = manifest,
  }

  local n, path = Generations.write(ctx, stateDir, gen)
  gen.generation = n

  -- /etc/arch-lua: what this machine is running, readable without the repo.
  Machine.record(ctx, manifest, {
    generation = n,
    manifestHash = manifestHash,
    host = manifest.host,
    createdAt = gen.createdAt,
    complete = gen.complete,
    repo = ctx.repoRoot or ctx.repo or "",
  })

  return {
    generation = n,
    path = path,
    complete = execReport.ok,
    applied = execReport.applied,
    failed = execReport.failed,
    backupDir = backupDir,
    backups = backups,
  }
end

return M
