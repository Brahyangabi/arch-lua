-- lib/rollback.lua -- put the machine back to what an earlier generation left.
--
-- Rollback restores only what arch-lua actually recorded, which is the whole
-- point of the generations: the pre-image of every file an apply overwrote
-- (backups/NNNN/<path>), the files that apply created (nothing to restore, so
-- they are deleted if they are still the bytes we wrote), and the versions of
-- the packages that generation touched.
--
-- Two rules decide the shape of this module:
--
--   * never silently half-roll-back. Anything that cannot be put back is named
--     in the report with the reason, and the exit code is non-zero. A file
--     whose backup is gone, or a package whose version is not in the pacman
--     cache any more, is a fact to state, not a failure to hide.
--   * only owned state. Accounts and systemd units have no recorded prior
--     state, so they are left alone and the report says so. No snapshots, no
--     assumptions about btrfs.
--
-- A rollback writes a generation of its own, with the current content saved as
-- a backup first, so rolling back a rollback is how you undo it.

local U = require("lib.util")
local Tools = require("lib.tools")
local Sha = require("lib.sha256")
local Generations = require("lib.generations")
local Machine = require("lib.machine")
local Pacman = require("lib.backends.pacman")

local M = {}

M.DEFAULT_STATE_DIR = "/var/lib/arch-lua"
M.DEFAULT_RUN_DIR = "/run/arch-lua"

function M.backupDir(stateDir, n)
  return string.format("%s/backups/%04d", stateDir, n)
end

local function genName(n)
  return string.format("%04d", n)
end

--- Which generations `rollback [N]` reverts, newest first.
--
-- `rollback`      -> the newest generation
-- `rollback N`    -> every generation newer than N, so the machine ends up as
--                    it was right after N applied (N = 0 means "before the
--                    first one")
function M.select(ctx, stateDir, wanted)
  local numbers = Generations.list(ctx, stateDir)
  if #numbers == 0 then
    return nil, string.format("no generations in %s",
      Tools.path(ctx, Generations.dir(ctx, stateDir)))
  end

  local newest = numbers[#numbers]
  local target
  if wanted ~= nil then
    if not tostring(wanted):match("^%d+$") then
      return nil, string.format(
        "'%s' is not a generation number (arch-lua generations lists them)",
        tostring(wanted))
    end
    target = tonumber(wanted)
    if target >= newest then
      return nil, string.format(
        "generation %s is the newest one; there is nothing newer to revert",
        genName(newest))
    end
    if target > 0 and not Generations.read(ctx, stateDir, target) then
      return nil, string.format("there is no generation %s in %s",
        genName(target), Tools.path(ctx, Generations.dir(ctx, stateDir)))
    end
  else
    target = 0
    for i = #numbers - 1, 1, -1 do
      target = numbers[i]
      break
    end
  end

  local reverted = {}
  for i = #numbers, 1, -1 do
    if numbers[i] > target then reverted[#reverted + 1] = numbers[i] end
  end
  return { target = target, reverted = reverted, newest = newest }
end

--- The mode to restore a file with when the target generation does not say:
-- whatever it has now is a better guess than 0644.
local function currentMode(ctx, path)
  local meta = Tools.stat(ctx, path)
  return meta and meta.mode or nil
end

--- Read-only: everything a rollback to `selection.target` would do.
function M.plan(ctx, stateDir, selection, opts)
  opts = opts or {}
  local plan = {
    target = selection.target,
    reverted = selection.reverted,
    restore = {}, remove = {}, missing = {},
    downgrade = {}, reinstall = {}, cannotGoBack = {},
    changed = {}, added = {}, notes = {},
    packagesRequested = opts.packages and true or false,
    targetManifest = nil, targetHash = nil, host = nil,
  }

  local targetGen = nil
  if selection.target > 0 then
    targetGen = Generations.read(ctx, stateDir, selection.target)
    if not targetGen then
      return nil, string.format("generation %s is missing from %s",
        genName(selection.target),
        Tools.path(ctx, Generations.dir(ctx, stateDir)))
    end
    plan.targetManifest = targetGen.manifest
    plan.targetHash = targetGen.manifestHash
    plan.host = targetGen.host
  end

  local wantedVersions = (targetGen and targetGen.versions) or {}
  local modeOf = {}
  for _, f in ipairs((plan.targetManifest or {}).files or {}) do
    modeOf[f.path] = f.mode
  end

  local restored, removed = {}, {}
  -- Oldest first: for a range, the pre-image that matters is the one the
  -- oldest reverted generation saved, and a file created anywhere inside the
  -- range is a file that did not exist before it.
  local order = {}
  for i = #selection.reverted, 1, -1 do order[#order + 1] = selection.reverted[i] end
  for _, n in ipairs(order) do
    local gen = Generations.read(ctx, stateDir, n)
    if not gen then
      plan.notes[#plan.notes + 1] = string.format(
        "generation %s is gone; what it changed cannot be read back", genName(n))
    else
      plan.host = plan.host or gen.host

      -- 1. the pre-images this generation saved
      local backups = {}
      for _, p in ipairs(gen.backups or {}) do backups[#backups + 1] = p end
      table.sort(backups)
      for _, path in ipairs(backups) do
        if not restored[path] and not removed[path] then
          restored[path] = n
          local content = Tools.readFile(ctx, M.backupDir(stateDir, n) .. path)
          if content then
            plan.restore[#plan.restore + 1] = {
              path = path, from = n, bytes = #content,
              content = content, mode = modeOf[path] or currentMode(ctx, path),
            }
          else
            plan.missing[#plan.missing + 1] = { path = path, from = n }
          end
        end
      end

      -- 2. files this generation created: our bytes, so ours to remove
      local hashes = {}
      for _, f in ipairs((gen.manifest or {}).files or {}) do hashes[f.path] = f.sha256 end
      local created, detailed = {}, false
      for _, a in ipairs(gen.actions or {}) do
        if a.backend == "files" and a.path then
          detailed = true
          if a.op == "write" and a.created then created[#created + 1] = a.path end
        end
      end
      if not detailed then
        plan.notes[#plan.notes + 1] = string.format(
          "generation %s predates per-file detail; files it created were left in place",
          genName(n))
      end
      table.sort(created)
      for _, path in ipairs(created) do
        if not removed[path] and not restored[path] then
          removed[path] = n
          local existing = Tools.readFile(ctx, path)
          if existing == nil then
            -- already gone: nothing to do, and nothing worth reporting
          elseif hashes[path] and Sha.hex(existing) == hashes[path] then
            plan.remove[#plan.remove + 1] = { path = path, from = n, content = existing }
          else
            plan.notes[#plan.notes + 1] = string.format(
              "%s was created by generation %s but edited since; left in place",
              path, genName(n))
          end
        end
      end

    end
  end

  -- Packages are a separate decision. `pacman -Syu` inside a generation can
  -- move hundreds of versions that no record attributes to a file change, so
  -- restoring them is opt-in (`--packages`) and named, not a side effect of
  -- undoing a config.
  local current = Pacman.versions(ctx)
  if next(wantedVersions) == nil and not current then
    -- nothing was recorded and nothing can be read: stay quiet
  elseif not current then
    plan.notes[#plan.notes + 1] =
      "package versions are unknown here (no pacman); package versions were left alone"
  else
    for name, version in pairs(wantedVersions) do
      if current[name] ~= version then plan.changed[#plan.changed + 1] = name end
    end
    for name in pairs(current) do
      if wantedVersions[name] == nil then plan.added[#plan.added + 1] = name end
    end
    table.sort(plan.changed)
    table.sort(plan.added)

    if plan.packagesRequested then
      for _, name in ipairs(plan.changed) do
        local want, have = wantedVersions[name], current[name]
        local file = Pacman.cachedFile(ctx, name, want)
        if not file then
          plan.cannotGoBack[#plan.cannotGoBack + 1] = { name = name, to = want, have = have }
        elseif have then
          plan.downgrade[#plan.downgrade + 1] = { name = name, from = have, to = want, file = file }
        else
          plan.reinstall[#plan.reinstall + 1] = { name = name, to = want, file = file }
        end
      end
    end
  end

  if selection.target == 0 then
    plan.notes[#plan.notes + 1] =
      "this reverts the first generation: there is no earlier desired state to remember, so /etc/arch-lua keeps describing the last apply"
  end

  return plan
end

--- Would this plan change anything?
function M.empty(plan)
  return #plan.restore == 0 and #plan.remove == 0
    and #plan.downgrade == 0 and #plan.reinstall == 0
end

local function listSome(list, limit)
  limit = limit or 6
  if #list <= limit then return table.concat(list, ", ") end
  return table.concat(list, ", ", 1, limit)
    .. string.format(", ... (%d more)", #list - limit)
end

--- Ascending, for reading: the numbers are reverted newest first, but
-- "0002, 0003 undone" is what a human expects to see.
local function genNames(numbers)
  local sorted = {}
  for _, n in ipairs(numbers) do sorted[#sorted + 1] = n end
  table.sort(sorted)
  local out = {}
  for _, n in ipairs(sorted) do out[#out + 1] = genName(n) end
  return table.concat(out, ", ")
end

function M.render(plan, opts)
  opts = opts or {}
  local lines = {}

  local headline
  if plan.target > 0 then
    headline = string.format("arch-lua rollback -- %s undone, machine as of %s",
      genNames(plan.reverted), genName(plan.target))
  else
    headline = string.format("arch-lua rollback -- %s undone, machine as it was before the first apply",
      genNames(plan.reverted))
  end
  lines[#lines + 1] = headline
  lines[#lines + 1] = ""

  if M.empty(plan) and #plan.missing == 0 then
    lines[#lines + 1] = "  nothing recorded to put back for this generation"
  elseif not M.empty(plan) then
    for _, r in ipairs(plan.restore) do
      lines[#lines + 1] = string.format("  restore    %s (%s, from %s)", r.path,
        U.humanBytes(r.bytes), genName(r.from))
    end
    for _, r in ipairs(plan.remove) do
      lines[#lines + 1] = string.format("  remove     %s (created by %s)", r.path, genName(r.from))
    end
    for _, d in ipairs(plan.downgrade) do
      lines[#lines + 1] = string.format("  downgrade  %s %s -> %s (from %s)",
        d.name, d.from, d.to, d.file)
    end
    for _, d in ipairs(plan.reinstall) do
      lines[#lines + 1] = string.format("  reinstall  %s %s (from %s)", d.name, d.to, d.file)
    end
  end

  local notes = {}
  for _, m in ipairs(plan.missing) do
    notes[#notes + 1] = string.format(
      "cannot restore %s: the backup in %s is gone", m.path,
      genName(m.from) .. "/" .. m.path)
  end
  for _, c in ipairs(plan.cannotGoBack) do
    notes[#notes + 1] = string.format(
      "cannot go back on %s: %s is not in /var/cache/pacman/pkg%s", c.name, c.to,
      c.have and string.format(" (installed: %s)", c.have) or " (no longer installed)")
  end
  if #plan.changed > 0 or #plan.added > 0 then
    if plan.packagesRequested then
      if #plan.added > 0 then
        notes[#notes + 1] = string.format(
          "%d package(s) were installed since %s and stay installed: %s",
          #plan.added,
          plan.target > 0 and genName(plan.target) or "the first generation",
          listSome(plan.added))
      end
    else
      notes[#notes + 1] = string.format(
        "package versions were left alone: %d changed since %s, %d installed since",
        #plan.changed,
        plan.target > 0 and genName(plan.target) or "the first generation",
        #plan.added)
      if #plan.changed > 0 then
        notes[#notes + 1] =
          "  apply --packages restores the recorded versions from /var/cache/pacman/pkg"
      end
    end
  end
  if plan.packagesRequested and #plan.changed == 0 then
    notes[#notes + 1] = "no package version differs from " ..
      (plan.target > 0 and genName(plan.target) or "the first generation")
  end
  notes[#notes + 1] = "accounts and systemd units are not rolled back (no recorded prior state)"
  for _, n in ipairs(plan.notes) do notes[#notes + 1] = n end

  if #notes > 0 then
    lines[#lines + 1] = ""
    for _, n in ipairs(notes) do lines[#lines + 1] = "  " .. n end
  end

  if opts.note then
    lines[#lines + 1] = ""
    lines[#lines + 1] = opts.note
  end
  return table.concat(lines, "\n")
end

--- Execute a rollback plan. Returns a report; never raises for one bad file.
-- opts = { stateDir, runDir }
function M.execute(ctx, plan, opts)
  opts = opts or {}
  local stateDir = opts.stateDir
  local generation = Generations.nextNumber(ctx, stateDir)
  local backupDir = M.backupDir(stateDir, generation)
  local report = { applied = {}, failed = {}, complete = true, generation = generation }
  local saved = {}

  local function record(entry, ok, message)
    entry.ok = ok
    entry.message = message
    if ok then
      report.applied[#report.applied + 1] = entry
    else
      report.complete = false
      report.failed[#report.failed + 1] = entry
    end
  end

  -- Save the current content before touching a path, once per path, so this
  -- generation can itself be rolled back.
  local function save(path, current)
    if saved[path] or current == nil then return true end
    saved[path] = true
    local ok, err = Tools.writeAbs(Tools.path(ctx, backupDir .. path), current)
    if not ok then
      Tools.warn(ctx, "could not save %s before changing it: %s", path, tostring(err))
    end
    return ok
  end

  -- Packages first: a downgrade rewrites files the package owns, and the files
  -- below are ours, so ours get the last word.
  local installs = {}
  for _, d in ipairs(plan.downgrade) do installs[#installs + 1] = d end
  for _, d in ipairs(plan.reinstall) do installs[#installs + 1] = d end
  if #installs > 0 then
    local names = {}
    for _, d in ipairs(installs) do names[#names + 1] = d.name end
    local ok, message = Pacman.downgrade(ctx, installs)
    record({ backend = "pacman", op = "downgrade", packages = names,
      description = "restore " .. #names .. " package version(s)" }, ok, message)
  end

  for _, r in ipairs(plan.restore) do
    save(r.path, Tools.readFile(ctx, r.path))
    local ok, err = Tools.writeFile(ctx, r.path, r.content, r.mode)
    record({ backend = "files", op = "restore", path = r.path,
        description = "restore " .. r.path .. " from " .. genName(r.from) },
      ok and true or false,
      ok and string.format("restored %s from %s", r.path, genName(r.from))
        or ("could not restore " .. r.path .. ": " .. tostring(err)))
  end

  for _, r in ipairs(plan.remove) do
    save(r.path, r.content)
    local ok = Tools.removeFile(ctx, r.path)
    record({ backend = "files", op = "remove", path = r.path,
        description = "remove " .. r.path .. " (created by " .. genName(r.from) .. ")" },
      ok,
      ok and string.format("removed %s (created by %s)", r.path, genName(r.from))
        or ("could not remove " .. r.path))
  end

  local backupList = {}
  for path in pairs(saved) do backupList[#backupList + 1] = path end
  table.sort(backupList)

  local gen = {
    host = plan.host,
    kind = "rollback",
    revertedTo = plan.target,
    reverted = plan.reverted,
    createdAt = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    complete = report.complete,
    manifestHash = plan.targetHash,
    actions = {},
    backups = backupList,
    versions = Pacman.versions(ctx) or {},
    manifest = plan.targetManifest,
  }
  for _, e in ipairs(report.applied) do gen.actions[#gen.actions + 1] = e end
  for _, e in ipairs(report.failed) do gen.actions[#gen.actions + 1] = e end

  local n, path = Generations.write(ctx, stateDir, gen)
  report.generation = n
  report.path = path

  if plan.targetManifest then
    Machine.record(ctx, plan.targetManifest, {
      generation = n,
      manifestHash = plan.targetHash,
      host = plan.host,
      createdAt = gen.createdAt,
      complete = gen.complete,
      repo = ctx.repoRoot or "",
    })
  end

  return report
end

return M
