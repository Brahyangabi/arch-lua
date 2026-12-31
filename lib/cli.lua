-- lib/cli.lua -- the `arch-lua` command line.
--
-- `plan` reads the system and prints a diff. `apply` is the only command that
-- changes anything, it always shows the diff first, and it needs root unless
-- you point it at a fake root with --root-dir.

local U = require("lib.util")
local Json = require("lib.json")
local Eval = require("lib.eval")
local Plan = require("lib.plan")
local Options = require("lib.options")
local Modules = require("lib.modules")
local FlakeRef = require("lib.flakeref")
local Lock = require("lib.lock")
local Scaffold = require("lib.scaffold")
local Tools = require("lib.tools")
local Apply = require("lib.apply")
local Reconcile = require("lib.reconcile")
local Generations = require("lib.generations")
local Rollback = require("lib.rollback")
local Gc = require("lib.gc")
local Machine = require("lib.machine")
local VERSION = require("lib.version")

local M = {}

local VALUE_FLAGS = {
  host = true, repo = true, entry = true, out = true, path = true,
  ["root-dir"] = true, overwrite = true, keep = true,
}

local USAGE = [==[
arch-lua -- declarative Arch Linux, evaluated in Lua

usage: arch-lua <command> [path[#host]] [options]

commands:
  plan                show what would change (read-only; the default)
  apply               converge the system to the profile, recording a generation
  generations         list applied generations
  rollback [N]        undo the newest generation (or everything newer than N)
  gc                  forget old generations and their backups
  machine             what /etc/arch-lua says this machine is running
  import-packages     write modules/packages.lua from what is installed here
  init [DIR]          create a working profile in DIR (default: .)
  eval                print the fully resolved config as JSON
  check               evaluate and report assertions/warnings
  flake               show the entry file: default host, hosts, inputs, lock
  lock                re-pin the entry file's `inputs` into arch-lua.lock
  options             list every declared option
  hosts               list hosts from flake-or-init.lua
  version             print the version

flake-style selection (the same idea as `nixos-rebuild --flake .#host`):
  arch-lua plan              default host, repo found above the cwd
  arch-lua plan .#desktop    host "desktop" from the repo in .
  arch-lua apply /srv/cfg#web

options:
  --host NAME         host to evaluate (default: the entry file's `default`)
  --repo DIR          config repository root (default: found by walking up
                      from the current directory for flake-or-init.lua)
  --entry FILE        entry file name (default: flake-or-init.lua)
  --json              machine readable output
  --diff              with `plan --json`: include the pending actions
  --defs              with `eval`: also show which module defined what
  --out FILE          write output to a file instead of stdout

apply options:
  --dry-run           compute and show the plan, change nothing
  --yes               do not ask for confirmation
  --no-remove         ignore archLua.prune for this run
  --no-upgrade        never run `pacman -Syu` before installing
  --path FILE        import-packages: where to write (default modules/packages.lua)
  --overwrite GLOB   apply: let pacman take over files it does not own
  --force            overwrite an existing file
  --root-dir DIR      operate on DIR as if it were / (rehearsal, tests)
  --verbose           print every command that runs

gc options:
  --keep N            how many generations to keep (default 10); the newest
                      complete one is always kept, it is the diff baseline
  --yes               do not ask for confirmation
  --dry-run           show what would be forgotten, change nothing

rollback options:
  --packages          also restore the package versions the target recorded,
                      from /var/cache/pacman/pkg (off by default: an apply's
                      `pacman -Syu` can move hundreds of them)
  --yes               do not ask for confirmation
  --dry-run           show what would be put back, change nothing

init options:
  --from-system       seed packages from the running machine (pacman -Qqen)
  --no-sway           generate the profile with sway disabled
  --force             overwrite existing files that differ

  -h, --help          this text
]==]

local function parseArgs(argv)
  local positional, flags = {}, {}
  local i = 1
  while i <= #argv do
    local a = argv[i]
    local key, val = a:match("^%-%-([%w%-]+)=(.*)$")
    if key then
      flags[key] = val
    elseif a:match("^%-%-") then
      key = a:sub(3)
      local nxt = argv[i + 1]
      if VALUE_FLAGS[key] and nxt and not nxt:match("^%-%-") then
        flags[key] = nxt
        i = i + 1
      else
        flags[key] = true
      end
    elseif a == "-h" then
      flags.help = true
    else
      positional[#positional + 1] = a
    end
    i = i + 1
  end
  return positional, flags
end

local function fileExists(p)
  local f = io.open(p, "r")
  if f then
    f:close()
    return true
  end
  return false
end

--- The working directory, always absolute.
--
-- `$PWD` is the cheap answer, but it is not always there: `sudo` drops it
-- (env_reset), as do some service managers. Falling back to "." then makes
-- every path relative, and a relative root turns "hosts/cachyos.lua" into
-- "/hosts/cachyos.lua" one layer down. Ask the kernel instead of guessing.
local function cwd()
  local env = os.getenv("PWD")
  if env and env ~= "" and env:sub(1, 1) == "/" then return env end
  local pipe = io.popen("pwd -P 2>/dev/null")
  if pipe then
    local out = pipe:read("a") or ""
    pipe:close()
    out = out:gsub("%s+$", "")
    if out:sub(1, 1) == "/" then return out end
  end
  return env ~= nil and env ~= "" and env or "/"
end

--- Locate the config repo: flake reference, --repo, $ARCH_LUA_REPO, then walk
-- up from the cwd looking for the entry file.
local function resolveRoot(flags, entryName, scriptDir, ref)
  if ref and ref.path then
    local root = U.absPath(cwd(), ref.path)
    if not fileExists(root .. "/" .. entryName) then
      error(string.format("arch-lua: no %s in %s", entryName, root), 0)
    end
    return root
  end
  if flags.repo then
    local root = U.absPath(cwd(), flags.repo)
    if not fileExists(root .. "/" .. entryName) then
      error(string.format("arch-lua: no %s in %s (from --repo)", entryName, root), 0)
    end
    return root
  end
  local env = os.getenv("ARCH_LUA_REPO")
  if env and env ~= "" then
    local root = U.absPath(cwd(), env)
    if not fileExists(root .. "/" .. entryName) then
      error(string.format("arch-lua: no %s in %s (from ARCH_LUA_REPO)", entryName, root), 0)
    end
    return root
  end
  local dir = U.normalizePath(cwd())
  while true do
    if fileExists(dir .. "/" .. entryName) then return U.absPath(cwd(), dir) end
    local parent = dir:match("^(.*)/[^/]*$")
    if not parent or parent == "" or parent == dir then break end
    dir = parent
  end
  local dev = (scriptDir or "."):match("^(.*)/[^/]*$")
  if dev and fileExists(dev .. "/" .. entryName) then return U.absPath(cwd(), dev) end
  return nil
end

local function writeOut(text, flags)
  flags = flags or {}
  if flags.out then
    local f, err = io.open(flags.out, "w")
    if not f then error("arch-lua: cannot write " .. tostring(err), 0) end
    f:write(text)
    if text:sub(-1) ~= "\n" then f:write("\n") end
    f:close()
    io.stderr:write("wrote " .. flags.out .. "\n")
  else
    io.write(text, "\n")
  end
end

local function reportWarnings(result)
  for _, w in ipairs(result.warnings) do
    io.stderr:write(string.format("warning: %s (%s)\n", w.message, w.origin))
  end
end

local function failAssertions(result)
  if #result.assertions == 0 then return end
  for _, a in ipairs(result.assertions) do
    io.stderr:write(string.format("error: %s (%s)\n", a.message, a.origin))
  end
  error(string.format("arch-lua: %d assertion(s) failed; config not applied",
    #result.assertions), 0)
end

local function reportLock(root, inputs)
  local status = Lock.check(root, inputs)
  if status.status == "ok" then return end
  io.stderr:write("warning: " .. Lock.describe(status) .. "\n")
  io.stderr:write("  run: arch-lua lock\n")
end

--- Evaluate the selected host. Returns result.
local function evaluate(flags, scriptDir, ref)
  local entryName = flags.entry or "flake-or-init.lua"
  local root = resolveRoot(flags, entryName, scriptDir, ref)
  if not root then
    error(string.format(
      "arch-lua: no config repo found (looked for %s upwards from %s)\n" ..
      "  run 'arch-lua init' here to create one, or pass --repo DIR / .#host",
      entryName, cwd()), 0)
  end

  local host = FlakeRef.pickHost(ref, flags.host)
  if not host then
    local entry = Modules.loadEntry(root, entryName)
    host = entry.default or U.sortedKeys(entry.hosts)[1]
  end

  local result = Eval.evaluate({ root = root, entry = entryName, host = host })
  result.root = root
  return result
end

--- The system-facing context: where to operate and how loudly.
local function buildContext(flags)
  local verbose = flags.verbose and true or false
  return Tools.new({
    rootDir = flags["root-dir"] or "/",
    toolPath = os.getenv("ARCH_LUA_TOOLPATH"),
    dryRun = flags["dry-run"] and true or false,
    log = function(msg)
      if verbose then io.stderr:write(msg .. "\n") end
    end,
  })
end

local function slimActions(plan)
  local out = {}
  for _, a in ipairs(plan.actions or {}) do
    local entry = {
      backend = a.backend,
      op = a.op,
      description = Reconcile.describe(a),
      priority = a.priority,
    }
    if a.packages then entry.packages = a.packages end
    if a.file then entry.path = a.file.path; entry.sha256 = a.file.sha256 end
    if a.unit then entry.unit = a.unit end
    if a.group then entry.group = a.group end
    if a.user then entry.user = a.user end
    if a.blocked then entry.blocked = true; entry.reason = a.reason end
    out[#out + 1] = entry
  end
  return out
end

-- Notes accumulate as we run (the lock, for instance, is only taken after the
-- plan is printed), so remember how many we have already shown.
local noteCursor = 0
local function printContextNotes(ctx)
  for i = noteCursor + 1, #ctx.warnings do
    io.stderr:write("note: " .. ctx.warnings[i] .. "\n")
  end
  noteCursor = #ctx.warnings
end

local function confirm(question)
  io.write(question)
  io.flush()
  local answer = io.read("l")
  if not answer then return false end
  answer = answer:gsub("%s+$", ""):lower()
  return answer == "y" or answer == "yes"
end

-- Commands ---------------------------------------------------------------

local commands = {}

commands.plan = function(flags, scriptDir, positional)
  local result = evaluate(flags, scriptDir, FlakeRef.parse(positional[2]))
  reportWarnings(result)
  reportLock(result.root, result.entry.inputs)
  failAssertions(result)

  local built = Plan.build(result.config, { host = result.host })
  for _, w in ipairs(built.warnings or {}) do
    io.stderr:write("warning: " .. w .. "\n")
  end

  local repoRoot = result.root

  local ctx = buildContext(flags)
  ctx.repoRoot = repoRoot
  local plan = Apply.planFor(ctx, built.manifest, {
    noRemove = flags["no-remove"],
    noUpgrade = flags["no-upgrade"],
  })
  printContextNotes(ctx)

  if flags.json then
    if flags.diff then
      writeOut(Json.encode({
        manifest = built.manifest,
        manifestHash = built.hash,
        actions = slimActions(plan),
        notes = ctx.warnings,
      }, { indent = 2 }), flags)
    else
      writeOut(Json.encode(built.manifest, { indent = 2 }), flags)
    end
  else
    writeOut(Plan.render(built, { plan = plan }), flags)
  end
  return 0
end

commands.apply = function(flags, scriptDir, positional)
  local result = evaluate(flags, scriptDir, FlakeRef.parse(positional[2]))
  reportWarnings(result)
  reportLock(result.root, result.entry.inputs)
  failAssertions(result)

  local built = Plan.build(result.config, { host = result.host })
  for _, w in ipairs(built.warnings or {}) do
    io.stderr:write("warning: " .. w .. "\n")
  end

  local repoRoot = result.root

  local ctx = buildContext(flags)
  ctx.repoRoot = repoRoot

  local plan = Apply.planFor(ctx, built.manifest, {
    noRemove = flags["no-remove"],
    noUpgrade = flags["no-upgrade"],
  })
  printContextNotes(ctx)

  local upToDate = #plan.actions == 0
  local note
  if upToDate then
    note = "(nothing to do: the system already matches this profile)"
  elseif flags["dry-run"] then
    note = "(dry run: nothing will be installed, written or reloaded)"
  else
    note = "(nothing applied yet: the plan below is what will run)"
  end

  if not flags.json then
    writeOut(Plan.render(built, {
      plan = plan,
      prune = built.manifest.packages.prune and not flags["no-remove"],
      note = note,
    }), flags)
  end

  if upToDate then
    if flags.json then
      writeOut(Json.encode({ host = built.manifest.host, changed = 0, actions = {} },
        { indent = 2 }), flags)
    end
    return 0
  end

  if flags["dry-run"] then
    if flags.json then
      writeOut(Json.encode({
        host = built.manifest.host, changed = #plan.actions, dryRun = true,
        actions = slimActions(plan),
      }, { indent = 2 }), flags)
    else
      io.write(string.format("\ndry run: %d action(s) would run\n", #plan.actions))
    end
    return 0
  end

  if not flags.yes then
    local target = Tools.isRealRoot(ctx) and "/" or ctx.rootDir
    if not confirm(string.format("\napply these %d change(s) to %s? [y/N] ",
        #plan.actions, target)) then
      io.stderr:write("aborted: nothing was changed\n")
      return 1
    end
  end

  -- Writing to the real filesystem needs root; a plan or a dry run does not.
  if Tools.isRealRoot(ctx) and not Tools.canChown(ctx) then
    error("arch-lua: apply needs root\n" ..
      "  try: sudo arch-lua apply   (or --root-dir DIR to rehearse elsewhere)", 0)
  end

  local locked, lockErr = Apply.acquireLock(ctx, built.manifest.settings.runDir)
  if not locked then error("arch-lua: " .. tostring(lockErr), 0) end
  printContextNotes(ctx)

  local okRun, report = pcall(Apply.transaction, ctx, built.manifest, built.hash, plan, {
    noRemove = flags["no-remove"],
    overwrite = flags.overwrite,
  })
  Apply.releaseLock(ctx, built.manifest.settings.runDir)
  if not okRun then error(report, 0) end

  if flags.json then
    writeOut(Json.encode({
      host = built.manifest.host,
      generation = report.generation,
      complete = report.complete,
      path = report.path,
      applied = #report.applied,
      failed = #report.failed,
      actions = slimActions(plan),
    }, { indent = 2 }), flags)
  else
    io.write("\n")
    for _, r in ipairs(report.applied) do
      io.write(string.format("  ok      %s\n", tostring(r.message)))
    end
    for _, f in ipairs(report.failed) do
      io.write(string.format("  FAILED  %s\n", tostring(f.err)))
    end
    io.write(string.format("\ngeneration %04d %s\n", report.generation,
      report.complete and "written" or "written (incomplete: some actions failed)"))
    io.write(string.format("  %d applied, %d failed\n", #report.applied, #report.failed))
    if not report.complete then
      io.write("  previous generations are untouched; fix the failures and re-run\n")
    end
  end
  return report.complete and 0 or 1
end

commands["import-packages"] = function(flags, scriptDir, positional)
  local result = evaluate(flags, scriptDir, FlakeRef.parse(positional[2]))
  local native, foreign, why = Scaffold.readInstalled()
  if not native then error("arch-lua: " .. tostring(why), 0) end

  if flags.json then
    writeOut(Json.encode({ packages = native, aurPackages = foreign }, { indent = 2 }), flags)
    return 0
  end

  -- Never repeat what a module already declares: that is a hard error later
  -- ("listed in both ..."), and the feature module is the better owner.
  local declared = {}
  local okBuilt, built = pcall(Plan.build, result.config, { host = result.host })
  if okBuilt then
    for _, p in ipairs(built.manifest.packages.explicit) do declared[p] = true end
    for _, p in ipairs(built.manifest.packages.aur) do declared[p] = true end
  else
    -- The usual reason to run this command is a profile that does not build
    -- yet (a package declared twice by a previous import). Use the resolved
    -- config directly so the command can still fix the problem it reports.
    io.stderr:write(string.format(
      "note: the profile does not build yet (%s)\n"
      .. "  filtering against the resolved config so this run can fix it\n",
      tostring(built):gsub("\n.*", "")))
    for _, p in ipairs(result.config.archLua.packages or {}) do declared[p] = true end
    for _, p in ipairs(result.config.archLua.aurPackages or {}) do declared[p] = true end
  end

  local function keep(list)
    local out, skipped = {}, 0
    for _, p in ipairs(list) do
      if declared[p] then skipped = skipped + 1 else out[#out + 1] = p end
    end
    return out, skipped
  end

  local nativeKeep, nativeSkipped = keep(native)
  local foreignKeep, foreignSkipped = keep(foreign)

  local text = Scaffold.renderPackages({ native = nativeKeep, foreign = foreignKeep })
  if flags["dry-run"] then
    io.write(text)
    return 0
  end

  local rel = flags.path or "modules/packages.lua"
  local path = U.absPath(result.root, rel)
  if fileExists(path) and not flags.force then
    error(string.format("arch-lua: %s already exists (pass --force to overwrite)", rel), 0)
  end
  local dir = path:match("^(.*)/[^/]*$")
  if dir then os.execute("mkdir -p " .. U.shellQuote(dir)) end
  local f, err = io.open(path, "w")
  if not f then error("arch-lua: cannot write " .. path .. ": " .. tostring(err), 0) end
  f:write(text)
  f:close()
  io.write(string.format("wrote %s: %d package(s), %d AUR\n",
    rel, #nativeKeep, #foreignKeep))
  local skipped = nativeSkipped + foreignSkipped
  if skipped > 0 then
    io.write(string.format(
      "  %d already declared by a module (not repeated here)\n", skipped))
  end
  return 0
end

commands.machine = function(flags, scriptDir, positional)
  local ctx = buildContext(flags)
  local info, reason = Machine.readActive(ctx)
  if not info then
    if flags.json then
      writeOut(Json.encode({ error = reason }, { indent = 2 }), flags)
    else
      io.stderr:write("no record: " .. tostring(reason) .. "\n")
      io.stderr:write("apply a profile first (sudo arch-lua apply), or read "
        .. "<root>/etc/arch-lua/manifest.json\n")
    end
    return 1
  end
  if flags.json then
    writeOut(Json.encode(info, { indent = 2 }), flags)
  else
    io.write(Machine.describe(info) .. "\n")
  end
  return 0
end

commands.generations = function(flags, scriptDir, positional)
  local result = evaluate(flags, scriptDir, FlakeRef.parse(positional[2]))
  local ctx = buildContext(flags)
  local stateDir = result.config.archLua.stateDir or "/var/lib/arch-lua"
  local numbers = Generations.list(ctx, stateDir)

  if flags.json then
    local out = {}
    for _, n in ipairs(numbers) do
      local gen = Generations.read(ctx, stateDir, n) or {}
      out[#out + 1] = {
        generation = n,
        host = gen.host,
        createdAt = gen.createdAt,
        complete = gen.complete and true or false,
        manifestHash = gen.manifestHash,
        actions = #(gen.actions or {}),
      }
    end
    writeOut(Json.encode(out, { indent = 2 }), flags)
    return 0
  end

  if #numbers == 0 then
    writeOut(string.format("no generations yet in %s", Tools.path(ctx, stateDir)), flags)
    return 0
  end

  local lines = {
    string.format("%-6s %-21s %-12s %-9s %-7s %s",
      "gen", "created (UTC)", "host", "complete", "actions", "manifest"),
  }
  for _, n in ipairs(numbers) do
    local gen = Generations.read(ctx, stateDir, n) or {}
    lines[#lines + 1] = string.format("%04d   %-21s %-12s %-9s %-7d %s",
      n, tostring(gen.createdAt or "?"), tostring(gen.host or "?"),
      gen.complete and "yes" or "no", #(gen.actions or {}),
      tostring(gen.manifestHash or "?"):gsub("^sha256:", ""):sub(1, 16))
  end
  writeOut(table.concat(lines, "\n"), flags)
  return 0
end

--- The state directory for a command that must work when the profile does not
-- evaluate: rolling back a broken config is exactly when you need it.
local function machineStateDir(flags, scriptDir, command)
  local okEval, result = pcall(evaluate, flags, scriptDir, nil)
  if okEval then
    return (result.config.archLua.stateDir or Rollback.DEFAULT_STATE_DIR),
      (result.config.archLua.runDir or Rollback.DEFAULT_RUN_DIR), result.root
  end
  local reason = tostring(result):gsub("^arch%-lua:%s*", "")
  io.stderr:write("note: the profile did not evaluate (" .. reason .. ")\n")
  io.stderr:write("note: using " .. Rollback.DEFAULT_STATE_DIR .. "; " .. command
    .. " needs the generations, not the repo\n")
  return Rollback.DEFAULT_STATE_DIR, Rollback.DEFAULT_RUN_DIR, nil
end

commands.gc = function(flags, scriptDir, positional)
  local stateDir, runDir, repoRoot = machineStateDir(flags, scriptDir, "gc")
  local ctx = buildContext(flags)
  ctx.repoRoot = repoRoot

  local keep = Gc.DEFAULT_KEEP
  if flags.keep ~= nil then
    local raw = tostring(flags.keep)
    if not raw:match("^%d+$") then
      error(string.format("arch-lua: --keep wants a number, not '%s'", raw), 0)
    end
    keep = tonumber(raw)
  end

  local plan = Gc.plan(ctx, stateDir, { keep = keep })

  local note
  if flags["dry-run"] then
    note = "(dry run: nothing was forgotten)"
  elseif not Gc.empty(plan) then
    note = "(nothing forgotten yet: the list below is what will go)"
  end

  if flags.json then
    writeOut(Json.encode({
      keep = Json.array(plan.keep),
      remove = Json.array(plan.remove),
      orphans = Json.array(plan.orphans),
      bytes = plan.bytes,
      measured = plan.measured,
      dryRun = flags["dry-run"] and true or false,
    }, { indent = 2 }), flags)
  else
    writeOut(Gc.render(plan, { note = note }), flags)
  end

  if flags["dry-run"] or Gc.empty(plan) then return 0 end

  if not flags.yes then
    local target = Tools.isRealRoot(ctx) and stateDir or ctx.rootDir .. stateDir
    if not confirm(string.format("\nforget %d generation(s) and %d orphaned backup(s) in %s? [y/N] ",
        #plan.remove, #plan.orphans, target)) then
      io.stderr:write("aborted: nothing was forgotten\n")
      return 1
    end
  end

  local locked, lockErr = Apply.acquireLock(ctx, runDir)
  if not locked then error("arch-lua: " .. tostring(lockErr), 0) end
  local okRun, report = pcall(Gc.execute, ctx, plan)
  Apply.releaseLock(ctx, runDir)
  printContextNotes(ctx)
  if not okRun then error(report, 0) end

  if flags.json then
    writeOut(Json.encode({
      removed = Json.array(report.removed),
      orphans = Json.array(report.orphaned),
      failed = Json.array(report.failed),
      bytes = plan.bytes,
    }, { indent = 2 }), flags)
  else
    io.write("\n")
    for _, n in ipairs(report.removed) do
      io.write(string.format("  forgot  generation %04d and its backups\n", n))
    end
    for _, name in ipairs(report.orphaned) do
      io.write(string.format("  removed orphaned backup %s\n", name))
    end
    for _, f in ipairs(report.failed) do
      io.write(string.format("  FAILED  %s: %s\n", tostring(f.what), tostring(f.err)))
    end
    if plan.measured then
      io.write(string.format("\n  freed about %s\n", U.humanBytes(plan.bytes)))
    end
    io.write(string.format("  %d generation(s) kept\n", #plan.keep))
  end
  return report.ok and 0 or 1
end

local function generationList(numbers)
  local out = {}
  for _, n in ipairs(numbers) do out[#out + 1] = string.format("%04d", n) end
  return table.concat(out, ", ")
end

commands.rollback = function(flags, scriptDir, positional)
  local stateDir, runDir, repoRoot = machineStateDir(flags, scriptDir, "rollback")
  local ctx = buildContext(flags)
  ctx.repoRoot = repoRoot

  local selection, selectionErr = Rollback.select(ctx, stateDir, positional[2])
  if not selection then error("arch-lua: " .. tostring(selectionErr), 0) end

  local plan, planErr = Rollback.plan(ctx, stateDir, selection,
    { packages = flags.packages })
  if not plan then error("arch-lua: " .. tostring(planErr), 0) end

  local note
  if flags["dry-run"] then
    note = "(dry run: nothing was restored, removed or downgraded)"
  else
    note = "(nothing restored yet: the list below is what will run)"
  end

  if flags.json then
    local restore, remove = {}, {}
    for _, r in ipairs(plan.restore) do
      restore[#restore + 1] = { path = r.path, from = r.from, bytes = r.bytes }
    end
    for _, r in ipairs(plan.remove) do
      remove[#remove + 1] = { path = r.path, createdBy = r.from }
    end
    writeOut(Json.encode({
      target = plan.target,
      reverted = Json.array(plan.reverted),
      restore = Json.array(restore),
      remove = Json.array(remove),
      downgrade = Json.array(plan.downgrade),
      reinstall = Json.array(plan.reinstall),
      cannotGoBack = Json.array(plan.cannotGoBack),
      missingBackups = Json.array(plan.missing),
      changedPackages = Json.array(plan.changed),
      addedPackages = Json.array(plan.added),
      dryRun = flags["dry-run"] and true or false,
    }, { indent = 2 }), flags)
  else
    writeOut(Rollback.render(plan, { note = note }), flags)
  end

  -- Things that cannot be put back are stated, not hidden; the exit code says
  -- the rollback was not whole.
  local incomplete = #plan.missing > 0 or #plan.cannotGoBack > 0

  if flags["dry-run"] then return incomplete and 1 or 0 end

  if Rollback.empty(plan) then
    -- everything the generation changed is already gone or unrestorable; the
    -- notes above said which. Do not write a generation that says nothing.
    if not incomplete then
      writeOut("nothing to roll back: this generation recorded no file changes", flags)
    end
    return incomplete and 1 or 0
  end

  if Tools.isRealRoot(ctx) and not Tools.canChown(ctx) then
    error("arch-lua: rollback needs root\n" ..
      "  try: sudo arch-lua rollback   (or --root-dir DIR to rehearse elsewhere)", 0)
  end

  if not flags.yes then
    local target = Tools.isRealRoot(ctx) and "/" or ctx.rootDir
    if not confirm(string.format("\nroll back to %s on %s? [y/N] ",
        plan.target > 0 and string.format("generation %04d", plan.target) or "before the first generation",
        target)) then
      io.stderr:write("aborted: nothing was changed\n")
      return 1
    end
  end

  local locked, lockErr = Apply.acquireLock(ctx, runDir)
  if not locked then error("arch-lua: " .. tostring(lockErr), 0) end
  local okRun, report = pcall(Rollback.execute, ctx, plan, {
    stateDir = stateDir, runDir = runDir,
  })
  Apply.releaseLock(ctx, runDir)
  printContextNotes(ctx)
  if not okRun then error(report, 0) end

  if flags.json then
    writeOut(Json.encode({
      generation = report.generation, complete = report.complete,
      target = plan.target, reverted = plan.reverted,
      applied = #report.applied, failed = #report.failed,
      cannotGoBack = plan.cannotGoBack,
    }, { indent = 2 }), flags)
  else
    io.write("\n")
    for _, r in ipairs(report.applied) do
      io.write(string.format("  ok      %s\n", tostring(r.message)))
    end
    for _, f in ipairs(report.failed) do
      io.write(string.format("  FAILED  %s\n", tostring(f.message)))
    end
    io.write(string.format("\ngeneration %04d written (rollback of %s)\n",
      report.generation, generationList(plan.reverted)))
    io.write("  roll it back the same way to undo this\n")
  end

  return (report.complete and not incomplete) and 0 or 1
end

commands.init = function(flags, scriptDir, positional)
  local dir = positional[2] or "."
  local root = U.absPath(cwd(), dir)
  local host = flags.host and Scaffold.sanitizeName(flags.host, "host name") or Scaffold.detectHostName()

  local notes = {}
  local packages, aur, user
  if flags["from-system"] then
    local native, foreign, why = Scaffold.readInstalled()
    if not native then
      notes[#notes + 1] = why
      notes[#notes + 1] = "starting from the base package set only"
    else
      packages = Scaffold.seedPackages(native)
      aur = foreign or {}
      user = user or Scaffold.detectUser()
      notes[#notes + 1] = string.format("seeded %d package(s) from this machine",
        #packages + #(aur or {}))
    end
  end

  local actions = Scaffold.write(root, {
    host = host,
    packages = packages or {},
    aurPackages = aur or {},
    user = user,
    sway = not flags["no-sway"],
    force = flags.force and true or false,
  })

  local entryName = flags.entry or "flake-or-init.lua"
  local entryInputs = {}
  local okLoad, entry = pcall(Modules.loadEntry, root, entryName)
  if okLoad and type(entry) == "table" and type(entry.inputs) == "table" then
    entryInputs = entry.inputs
  end
  local lockAction = Lock.sync(root, entryInputs)
  actions[#actions + 1] = { path = Lock.FILE, action = lockAction }

  local created, unchanged = 0, 0
  for _, a in ipairs(actions) do
    if a.action == "unchanged" then
      unchanged = unchanged + 1
      io.write(string.format("  %-10s %s\n", "keep", a.path))
    else
      created = created + 1
      io.write(string.format("  %-10s %s\n", a.action, a.path))
    end
  end

  io.write(string.format("\nprofile '%s' in %s (%d written, %d unchanged)\n",
    host, root, created, unchanged))
  for _, note in ipairs(notes) do
    io.stderr:write("note: " .. note .. "\n")
  end
  io.write(string.format([[
next:
  1. edit %s/hosts/%s.lua   (the only machine-specific file)
  2. arch-lua plan
  3. sudo arch-lua apply
]], root == cwd() and "." or root, host))
  return 0
end

commands.eval = function(flags, scriptDir, positional)
  local result = evaluate(flags, scriptDir, FlakeRef.parse(positional[2]))
  reportWarnings(result)
  reportLock(result.root, result.entry.inputs)
  failAssertions(result)
  if flags.json or not flags.defs then
    writeOut(Json.encode(result.config, { indent = 2 }), flags)
  end
  if flags.defs then
    local lines = { "host: " .. result.host, "modules:" }
    for _, m in ipairs(result.modules) do lines[#lines + 1] = "  " .. m.rel end
    lines[#lines + 1] = ""
    for _, key in ipairs(U.sortedKeys(result.provenance)) do
      local p = result.provenance[key]
      local encoded = Json.encode(p.value)
      if #encoded > 160 then encoded = encoded:sub(1, 157) .. "..." end
      lines[#lines + 1] = string.format("%s = %s", key, encoded)
      if p.usedDefault then lines[#lines + 1] = "  (default)" end
      for _, d in ipairs(p.active) do
        lines[#lines + 1] = string.format("  %s  priority %d", d.origin, d.prio)
      end
    end
    writeOut(table.concat(lines, "\n"), flags)
  end
  return 0
end

commands.check = function(flags, scriptDir, positional)
  local result = evaluate(flags, scriptDir, FlakeRef.parse(positional[2]))
  reportWarnings(result)
  reportLock(result.root, result.entry.inputs)
  if #result.assertions > 0 then
    failAssertions(result)
  end

  -- Evaluation alone is not "valid": the manifest validates package lists and
  -- file specs, and that is where a duplicate declaration ("listed in both
  -- packages and aurPackages") is caught. check should be the command that
  -- finds it, not plan.
  local ok, built = pcall(Plan.build, result.config, { host = result.host })
  if not ok then
    if flags.json then
      writeOut(Json.encode({ host = result.host, valid = false,
        error = tostring(built) }, { indent = 2 }), flags)
    else
      io.stderr:write(tostring(built):gsub("^arch%-lua: ", "arch-lua: ") .. "\n")
    end
    return 1
  end

  local warnings = #(built.warnings or {})
  local summary = string.format(
    "ok: %s evaluated, %d options, %d module(s), 0 assertion failures, manifest valid",
    result.host, result.optionCount, #result.modules)
  if flags.json then
    writeOut(Json.encode({
      host = result.host, valid = true, options = result.optionCount,
      modules = #result.modules, assertions = 0, warnings = warnings,
      manifestHash = built.hash,
    }, { indent = 2 }), flags)
  else
    writeOut(summary, flags)
    for _, w in ipairs(built.warnings or {}) do
      io.stderr:write("warning: " .. w .. "\n")
    end
  end
  return 0
end

commands.flake = function(flags, scriptDir, positional)
  local entryName = flags.entry or "flake-or-init.lua"
  local root = resolveRoot(flags, entryName, scriptDir, FlakeRef.parse(positional[2]))
  if not root then error("arch-lua: no config repo found (try 'arch-lua init')", 0) end
  local entry = Modules.loadEntry(root, entryName)
  local status = Lock.check(root, entry.inputs)

  if flags.json then
    writeOut(Json.encode({
      entry = root .. "/" .. entryName,
      default = entry.default,
      hosts = entry.hosts,
      inputs = entry.inputs or {},
      lock = { status = status.status, detail = status.stale, reason = status.reason },
    }, { indent = 2 }), flags)
    return 0
  end

  local out = {
    string.format("%-9s %s", "flake", root .. "/" .. entryName),
    string.format("%-9s %s", "default", tostring(entry.default or "(none)")),
  }
  local first = true
  for _, name in ipairs(U.sortedKeys(entry.hosts)) do
    out[#out + 1] = string.format("%-9s %s -> %s", first and "hosts" or "",
      name, entry.hosts[name])
    first = false
  end

  local inputNames = U.sortedKeys(entry.inputs or {})
  if #inputNames == 0 then
    out[#out + 1] = string.format("%-9s %s", "inputs", "(none declared)")
  end
  for _, name in ipairs(inputNames) do
    out[#out + 1] = string.format("%-9s %s = %s", name == inputNames[1] and "inputs" or "",
      name, Json.encode(entry.inputs[name]))
  end
  out[#out + 1] = string.format("%-9s %s", "lock", Lock.describe(status))
  writeOut(table.concat(out, "\n"), flags)
  return 0
end

commands.lock = function(flags, scriptDir, positional)
  local entryName = flags.entry or "flake-or-init.lua"
  local root = resolveRoot(flags, entryName, scriptDir, FlakeRef.parse(positional[2]))
  if not root then error("arch-lua: no config repo found (try 'arch-lua init')", 0) end
  local entry = Modules.loadEntry(root, entryName)
  local action = Lock.sync(root, entry.inputs or {})
  local n = 0
  for _ in pairs(entry.inputs or {}) do n = n + 1 end
  writeOut(string.format("%s: %s (%d input%s)", Lock.FILE, action, n, n == 1 and "" or "s"), flags)
  return 0
end

commands.options = function(flags, scriptDir, positional)
  local entryName = flags.entry or "flake-or-init.lua"
  local ref = FlakeRef.parse(positional[2])
  local root = resolveRoot(flags, entryName, scriptDir, ref)
  if not root then error("arch-lua: no config repo found", 0) end
  local host = FlakeRef.pickHost(ref, flags.host)
  if not host then
    local entry = Modules.loadEntry(root, entryName)
    host = entry.default or U.sortedKeys(entry.hosts)[1]
  end
  local loaded = Modules.load(root, entryName, host)
  local reg = Options.new()
  for _, mod in ipairs(loaded.modules) do
    if mod.options then Options.addModule(reg, mod.options, mod.rel) end
  end

  local rows = {}
  for _, node in ipairs(Options.leaves(reg)) do
    rows[#rows + 1] = {
      key = node.key,
      type = node.type.name,
      default = node.hasDefault and Json.encode(node.default) or "-",
      description = node.description or "",
      origin = node.declOrigin or "",
    }
  end
  table.sort(rows, function(a, b) return a.key < b.key end)

  if flags.json then
    writeOut(Json.encode(rows, { indent = 2 }), flags)
    return 0
  end
  local out = { string.format("%-40s %-24s %-12s %s", "option", "type", "default", "declared in") }
  for _, r in ipairs(rows) do
    local def = r.default
    if #def > 11 then def = def:sub(1, 8) .. "..." end
    out[#out + 1] = string.format("%-40s %-24s %-12s %s", r.key, r.type, def, r.origin)
    if r.description ~= "" then
      out[#out + 1] = string.format("%-40s %s", "", r.description)
    end
  end
  writeOut(table.concat(out, "\n"), flags)
  return 0
end

commands.hosts = function(flags, scriptDir, positional)
  local entryName = flags.entry or "flake-or-init.lua"
  local root = resolveRoot(flags, entryName, scriptDir, FlakeRef.parse(positional[2]))
  if not root then error("arch-lua: no config repo found (try 'arch-lua init')", 0) end
  local entry = Modules.loadEntry(root, entryName)
  if flags.json then
    writeOut(Json.encode(entry.hosts, { indent = 2 }), flags)
    return 0
  end
  local out = {}
  for _, name in ipairs(U.sortedKeys(entry.hosts)) do
    local mark = (name == entry.default) and " (default)" or ""
    out[#out + 1] = string.format("%-16s %s%s", name, entry.hosts[name], mark)
  end
  writeOut(table.concat(out, "\n"), flags)
  return 0
end

commands.version = function(flags)
  writeOut("arch-lua " .. VERSION, flags)
  return 0
end

--- Run the CLI. Returns the process exit code.
function M.main(argv, scriptDir)
  local positional, flags = parseArgs(argv)
  local command = positional[1] or "plan"

  if flags.help or command == "help" then
    io.write(USAGE)
    return 0
  end

  local handler = commands[command]
  if not handler then
    io.stderr:write(string.format("arch-lua: unknown command '%s'\n\n%s",
      tostring(command), USAGE))
    return 2
  end

  local ok, result = pcall(handler, flags, scriptDir, positional)
  if not ok then
    local msg = tostring(result)
    if not msg:match("^arch%-lua:") then msg = "arch-lua: " .. msg end
    io.stderr:write(msg .. "\n")
    return 1
  end
  return tonumber(result) or 0
end

return M
