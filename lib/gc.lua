-- lib/gc.lua -- keep the state directory from growing without bound.
--
-- Every apply keeps a copy of every file it replaced, under
-- <stateDir>/backups/<generation>/, and generations never expire on their own.
-- Field configs are small, but a machine that applies often (or a profile with
-- a few large files) accumulates for as long as it lives, and nothing else in
-- arch-lua is allowed to delete a generation behind your back.
--
-- So the rule here is deliberately narrow:
--
--   * keep the newest N generations (`--keep`, default 10);
--   * always keep the newest *complete* one, because that is the baseline the
--     next `apply` diffs against -- deleting it would make the next plan look
--     like a fresh machine;
--   * remove the generation file and its backups together, never one alone;
--   * remove a backups directory that has no generation file at all (a write
--     that failed halfway leaves one), and say so instead of hiding it.

local U = require("lib.util")
local Tools = require("lib.tools")
local Generations = require("lib.generations")

local M = {}

M.DEFAULT_KEEP = 10

--- Bytes in a directory tree. A generation that replaced nothing has no
-- backups directory at all, which is 0 bytes, not "unknown"; nil means the
-- measurement itself failed.
local function treeBytes(ctx, absDir)
  if not Tools.dirExists(ctx, absDir) then return 0 end
  local ok, out = Tools.query(ctx, "du -sb " .. U.shellQuote(Tools.path(ctx, absDir)) .. " 2>/dev/null")
  if not ok then return nil end
  local bytes = out:match("^%s*(%d+)")
  return bytes and tonumber(bytes) or nil
end

--- Which generations would survive, and which would go. Read-only.
function M.plan(ctx, stateDir, opts)
  opts = opts or {}
  local keepCount = opts.keep or M.DEFAULT_KEEP
  local numbers = Generations.list(ctx, stateDir)

  local plan = {
    stateDir = stateDir,
    keep = {},
    remove = {},
    orphans = {},
    bytes = 0,
    measured = true,
    keepCount = keepCount,
    reasons = {},
  }

  if #numbers == 0 then
    plan.orphans = M.orphanedBackups(ctx, stateDir)
    for _, dir in ipairs(plan.orphans) do
      local bytes = treeBytes(ctx, string.format("%s/backups/%s", stateDir, dir))
      plan.bytes = plan.bytes + (bytes or 0)
      if not bytes then plan.measured = false end
    end
    return plan
  end

  local kept = {}
  for i = math.max(1, #numbers - keepCount + 1), #numbers do
    kept[numbers[i]] = true
    plan.keep[#plan.keep + 1] = numbers[i]
  end

  -- The baseline `apply` needs. It is usually inside the window; after a run of
  -- failed applies it is not.
  local newestComplete = nil
  for i = #numbers, 1, -1 do
    local gen = Generations.read(ctx, stateDir, numbers[i])
    if gen and gen.complete then
      newestComplete = numbers[i]
      break
    end
  end
  if newestComplete and not kept[newestComplete] then
    kept[newestComplete] = true
    plan.keep[#plan.keep + 1] = newestComplete
    plan.reasons[#plan.reasons + 1] = string.format(
      "keeping generation %04d as well: it is the newest complete one, and the baseline `apply` diffs against",
      newestComplete)
  end
  table.sort(plan.keep)

  for _, n in ipairs(numbers) do
    if not kept[n] then
      plan.remove[#plan.remove + 1] = n
      local bytes = treeBytes(ctx, string.format("%s/backups/%04d", stateDir, n))
      plan.bytes = plan.bytes + (bytes or 0)
      if not bytes then plan.measured = false end
    end
  end

  -- backups directories left behind by a generation that was never written
  plan.orphans = M.orphanedBackups(ctx, stateDir, numbers)
  for _, name in ipairs(plan.orphans) do
    local bytes = treeBytes(ctx, string.format("%s/backups/%s", stateDir, name))
    plan.bytes = plan.bytes + (bytes or 0)
    if not bytes then plan.measured = false end
  end

  return plan
end

--- Backup directories whose generation has no JSON file. Returns names.
function M.orphanedBackups(ctx, stateDir, numbers)
  local dir = string.format("%s/backups", stateDir)
  local ok, out = Tools.query(ctx, "ls -1 " .. U.shellQuote(Tools.path(ctx, dir)) .. " 2>/dev/null")
  if not ok then return {} end

  local known = {}
  for _, n in ipairs(numbers or Generations.list(ctx, stateDir)) do
    known[string.format("%04d", n)] = true
  end
  local orphans = {}
  for name in out:gmatch("[^\n]+") do
    if name:match("^%d%d%d%d$") and not known[name] then
      orphans[#orphans + 1] = name
    end
  end
  table.sort(orphans)
  return orphans
end

--- Nothing to do?
function M.empty(plan)
  return #plan.remove == 0 and #plan.orphans == 0
end

function M.render(plan, opts)
  opts = opts or {}
  local lines = {}

  lines[#lines + 1] = string.format("arch-lua gc -- keeping the last %d generation(s)%s",
    plan.keepCount, opts.suffix or "")
  lines[#lines + 1] = ""

  if M.empty(plan) then
    lines[#lines + 1] = string.format("  nothing to forget: %d generation(s) on disk, all within the window",
      #plan.keep)
  else
    if #plan.remove > 0 then
      local names = {}
      for _, n in ipairs(plan.remove) do names[#names + 1] = string.format("%04d", n) end
      lines[#lines + 1] = "  forget     generation(s) " .. table.concat(names, ", ")
      lines[#lines + 1] = "             with their backups, so `rollback` can no longer reach them"
    end
    if #plan.orphans > 0 then
      lines[#lines + 1] = "  remove     orphaned backup(s) " .. table.concat(plan.orphans, ", ")
      lines[#lines + 1] = "             (no generation file: a run that never finished writing)"
    end
    if plan.measured then
      lines[#lines + 1] = string.format("             frees about %s", U.humanBytes(plan.bytes))
    else
      lines[#lines + 1] = "             size unknown (du is not available here)"
    end
  end

  if #plan.keep > 0 then
    local names = {}
    for _, n in ipairs(plan.keep) do names[#names + 1] = string.format("%04d", n) end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "  keeping    " .. table.concat(names, ", ")
  end
  for _, reason in ipairs(plan.reasons) do
    lines[#lines + 1] = "  " .. reason
  end

  if opts.note then
    lines[#lines + 1] = ""
    lines[#lines + 1] = opts.note
  end
  return table.concat(lines, "\n")
end

--- Forget the generations in the plan. Returns a report.
function M.execute(ctx, plan)
  local report = { removed = {}, orphaned = {}, failed = {}, bytes = 0, ok = true }

  for _, n in ipairs(plan.remove) do
    local name = string.format("%04d", n)
    local backups = string.format("%s/backups/%s", plan.stateDir, name)
    -- Belt and braces: this must be a generation directory and nothing else.
    if not backups:match("/backups/%d%d%d%d$") then
      report.failed[#report.failed + 1] = { what = backups, err = "refusing to remove an unexpected path" }
      report.ok = false
    else
      local okDir, errDir = Tools.removeTree(ctx, backups)
      local okGen = Tools.removeFile(ctx, Generations.path(ctx, plan.stateDir, n))
      if okDir and okGen then
        report.removed[#report.removed + 1] = n
      else
        report.ok = false
        report.failed[#report.failed + 1] = {
          what = "generation " .. name,
          err = tostring(errDir or "could not remove the generation file"),
        }
      end
    end
  end

  for _, name in ipairs(plan.orphans) do
    local dir = string.format("%s/backups/%s", plan.stateDir, name)
    if dir:match("/backups/%d%d%d%d$") then
      local ok, err = Tools.removeTree(ctx, dir)
      if ok then
        report.orphaned[#report.orphaned + 1] = name
      else
        report.ok = false
        report.failed[#report.failed + 1] = { what = dir, err = tostring(err) }
      end
    end
  end

  return report
end

return M
