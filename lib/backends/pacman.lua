-- lib/backends/pacman.lua -- packages.
--
-- Rules this backend refuses to break:
--   * never a partial upgrade: a sync (`pacman -Syu`) runs before anything is
--     installed or removed, and can be skipped only explicitly (`--no-upgrade`)
--   * installs always use `--needed`, so re-running is free
--   * removals only happen with archLua.prune = true (opt-in), never touch
--     archLua.keepPackages, and run last in the transaction
--   * AUR builds are flagged as unsandboxed, not hidden

local Tools = require("lib.tools")
local U = require("lib.util")

local M = {}

M.name = "pacman"
M.priority = 20

--- `--root-dir` must not become "install on the host anyway". When the context
-- is not the live root, pacman is pointed at the target's own database; a
-- target without one (a throwaway rehearsal directory) gets no package
-- actions at all, with a note, instead of quietly using the host's db.
local function targetArgs(ctx)
  if Tools.isRealRoot(ctx) then return {} end
  if not Tools.dirExists(ctx, "/var/lib/pacman") then return nil end
  return { "--root", ctx.rootDir, "--dbpath", Tools.path(ctx, "/var/lib/pacman") }
end

local function pacman(ctx, args)
  local extra = targetArgs(ctx)
  if extra == nil then return nil end
  local full = {}
  for _, a in ipairs(extra) do full[#full + 1] = a end
  for _, a in ipairs(args) do full[#full + 1] = a end
  return Tools.command(ctx, "pacman", full)
end

local function parseList(out)
  local set, list = {}, {}
  for raw in (out or ""):gmatch("[^\n]+") do
    local line = raw:gsub("%s+$", "")
    if line ~= "" then
      if not set[line] then
        set[line] = true
        list[#list + 1] = line
      end
    end
  end
  table.sort(list)
  return set, list
end

function M.detect(ctx)
  local state = {
    available = false,
    explicit = {}, explicitList = {},
    foreign = {}, foreignList = {},
  }
  local cmd = pacman(ctx, { "-Qqen" })
  if not cmd then
    state.reason = string.format("no pacman database in %s", tostring(ctx.rootDir))
    return state
  end
  local ok, out = Tools.query(ctx, cmd)
  if not ok then
    state.reason = "pacman -Qqen failed (is this an Arch system?)"
    return state
  end
  state.available = true
  state.explicit, state.explicitList = parseList(out)
  local okForeign, outForeign = Tools.query(ctx, pacman(ctx, { "-Qqem" }))
  if okForeign then state.foreign, state.foreignList = parseList(outForeign) end

  -- `-Qq` lists every installed package, explicit or pulled in as a dependency.
  -- A declared package that is installed as a dependency is *satisfied*: it does
  -- not need installing, it needs promoting, so that pacman knows a human wants
  -- it (and `prune` never takes it away). Without this, declaring alsa-plugins
  -- plans an "install" of something that is already on disk.
  local okAll, outAll = Tools.query(ctx, pacman(ctx, { "-Qq" }))
  if okAll then
    state.installed, state.installedList = parseList(outAll)
  else
    state.installed = state.explicit
    state.installedList = state.explicitList
  end
  return state
end

function M.plan(ctx, manifest, state, opts)
  opts = opts or {}
  local actions = {}

  if not state.available then
    Tools.warn(ctx, "package state unknown (%s); package changes are not planned",
      tostring(state.reason))
    return actions
  end

  local desired, desiredCount = {}, 0
  for _, p in ipairs(manifest.packages.explicit) do
    desired[p] = true
    desiredCount = desiredCount + 1
  end

  local installed = state.installed or state.explicit

  local missing, promote = {}, {}
  for _, p in ipairs(manifest.packages.explicit) do
    if not state.explicit[p] and not state.foreign[p] then
      if installed[p] then
        promote[#promote + 1] = p
      else
        missing[#missing + 1] = p
      end
    end
  end

  local missingAur, promoteAur = {}, {}
  for _, p in ipairs(manifest.packages.aur) do
    if not state.foreign[p] and not state.explicit[p] then
      if installed[p] then
        promoteAur[#promoteAur + 1] = p
      else
        missingAur[#missingAur + 1] = p
      end
    end
  end

  local promotes = {}
  for _, p in ipairs(promote) do promotes[#promotes + 1] = p end
  for _, p in ipairs(promoteAur) do promotes[#promotes + 1] = p end
  table.sort(promotes)

  -- A declared name that no repository has cannot be installed, and pacman
  -- aborts the *whole* transaction for it: one typo and 47 good packages do
  -- not install, which is exactly what happened with "delta" (the package is
  -- git-delta) and "watch" (a binary from procps-ng).
  if state.available and #manifest.packages.explicit > 0 then
    local ok, out = Tools.query(ctx, pacman(ctx, { "-Ssq" }))
    if ok then
      local known = {}
      for line in out:gmatch("[^\n]+") do
        local name = line:match("^(%S+)$")
        if name then known[name] = true end
      end
      if next(known) ~= nil then
        local unknown = {}
        for _, p in ipairs(manifest.packages.explicit) do
          -- a name that is only a *provider* is not in -Ssq either, which is
          -- the point: pacman cannot install "dxvk", only something that
          -- provides it
          if not known[p] and not state.installed[p] then unknown[#unknown + 1] = p end
        end
        if #unknown > 0 then
          Tools.warn(ctx,
            "%d declared package(s) match no package in the configured repos; " ..
            "pacman will abort the whole install for them: %s",
            #unknown, table.concat(unknown, ", "))
        end
      end
    end
  end

  -- A profile that declares a repo and then builds from the AUR what that repo
  -- already ships is doing the slow thing by accident. The synced database can
  -- answer this without touching the network.
  if state.available and #(manifest.packages.aur or {}) > 0
     and #(manifest.repos or {}) > 0 then
    local provided = {}
    for _, repo in ipairs(manifest.repos) do
      local ok, out = Tools.query(ctx, pacman(ctx, { "-Sl", repo.name }))
      if ok then
        for line in out:gmatch("[^\n]+") do
          local name = line:match("^%S+%s+(%S+)")
          if name then provided[name] = repo.name end
        end
      end
    end
    local moved = {}
    for _, p in ipairs(manifest.packages.aur) do
      if provided[p] then moved[#moved + 1] = p .. " [" .. provided[p] .. "]" end
    end
    if #moved > 0 then
      table.sort(moved)
      local shown = moved
      if #shown > 4 then
        shown = {}
        for i = 1, 4 do shown[i] = moved[i] end
        shown[#shown + 1] = string.format("... (%d more)", #moved - 4)
      end
      Tools.warn(ctx,
        "%d AUR package(s) already exist in a declared repo; move them to " ..
        "archLua.packages to install instead of build: %s",
        #moved, table.concat(shown, ", "))
    end
  end

  local extra = {}
  if manifest.packages.prune and not opts.noRemove then
    local keep = {}
    for _, p in ipairs(manifest.settings.keep or {}) do keep[p] = true end
    for _, p in ipairs(state.explicitList) do
      if not desired[p] and not keep[p] then extra[#extra + 1] = p end
    end
    for _, p in ipairs(state.foreignList or {}) do
      if not desired[p] and not keep[p] then extra[#extra + 1] = p end
    end
    table.sort(extra)
  end

  local willChange = #missing + #missingAur + #extra > 0
  if willChange and not opts.noUpgrade then
    actions[#actions + 1] = {
      backend = "pacman", op = "sync", priority = 10,
      command = "pacman -Syu --noconfirm",
    }
  end
  if #promotes > 0 then
    actions[#actions + 1] = {
      backend = "pacman", op = "asexplicit", priority = 15,
      packages = promotes, command = "pacman -D --asexplicit",
    }
  end
  if #missing > 0 then
    actions[#actions + 1] = {
      backend = "pacman", op = "install", priority = 20,
      packages = missing, command = "pacman -S --needed --noconfirm",
    }
  end
  if #missingAur > 0 then
    local helper = manifest.settings.aurHelper or "paru"
    local okHelper, helperPath = Tools.query(ctx, Tools.prefix(ctx, "command -v " .. helper))
    local present = okHelper and (helperPath or ""):gsub("%s+$", "") ~= ""
    actions[#actions + 1] = {
      backend = "pacman", op = "aur", priority = 25,
      packages = missingAur, helper = helper, available = present,
      command = helper .. " -S --needed --noconfirm",
    }
  end
  if #extra > 0 then
    actions[#actions + 1] = {
      backend = "pacman", op = "remove", priority = 90,
      packages = extra, command = "pacman -Rns --noconfirm",
    }
  end

  if desiredCount == 0 and manifest.packages.prune then
    Tools.warn(ctx, "archLua.packages is empty and prune is on: every explicit package would be removed")
  end

  return actions
end

--- pacman refuses to overwrite files it does not own, and reports it as a
-- commit error listing "pkg: /path exists in filesystem". That usually means a
-- stray install (npm -g, corepack enable, a curl | sh), so say what it means
-- and how to get past it deliberately.
local function conflictMessage(out, verb)
  local paths, seen = {}, {}
  for path in out:gmatch(":%s*(/[^%s]+) exists in filesystem") do
    if not seen[path] then
      seen[path] = true
      paths[#paths + 1] = path
    end
  end
  if #paths == 0 then return nil end
  return string.format(
    "%s failed: %d file(s) already exist and no package owns them: %s\n" ..
    "  they come from an install outside pacman (npm -g, `corepack enable`, a script)\n" ..
    "  remove them, or let pacman take them over: apply --overwrite '%s'",
    verb or "install", #paths, table.concat(paths, ", "), paths[1] .. "*")
end

local function withPackages(base, packages)
  local args = {}
  for i, a in ipairs(base) do args[i] = a end
  for _, p in ipairs(packages) do args[#args + 1] = p end
  return args
end

function M.apply(ctx, action, opts)
  opts = opts or {}
  if action.op == "sync" then
    local args = { "-Syu", "--noconfirm" }
    if opts.overwrite then
      args[#args + 1] = "--overwrite"
      args[#args + 1] = opts.overwrite
    end
    local ok, out = Tools.run(ctx, pacman(ctx, args))
    if not ok then
      local explained = conflictMessage(out or "", "upgrade")
      if explained then return false, explained end
      return false, "pacman -Syu failed: " .. (out or "")
    end
    return true, "system upgraded (pacman -Syu)"
  elseif action.op == "asexplicit" then
    local args = withPackages({ "-D", "--asexplicit", "--noconfirm" }, action.packages)
    local ok, out = Tools.run(ctx, pacman(ctx, args))
    if not ok then return false, "pacman -D --asexplicit failed: " .. (out or "") end
    return true, string.format("marked %d package(s) explicit", #action.packages)
  elseif action.op == "install" then
    local args = withPackages({ "-S", "--needed", "--noconfirm" }, action.packages)
    if opts.overwrite then
      args[#args + 1] = "--overwrite"
      args[#args + 1] = opts.overwrite
    end
    local ok, out = Tools.run(ctx, pacman(ctx, args))
    if not ok then
      local explained = conflictMessage(out or "")
      if explained then return false, explained end
      return false, "install failed: " .. (out or "")
    end
    return true, "installed " .. #action.packages .. " package(s)"
  elseif action.op == "remove" then
    if not opts.allowRemove then
      return false, "refusing to remove packages without prune enabled"
    end
    local args = withPackages({ "-Rns", "--noconfirm" }, action.packages)
    local ok, out = Tools.run(ctx, pacman(ctx, args))
    if not ok then return false, "remove failed: " .. (out or "") end
    return true, "removed " .. #action.packages .. " package(s)"
  elseif action.op == "aur" then
    if not action.available then
      return false, string.format(
        "%s is not installed, cannot build AUR packages: %s",
        action.helper, table.concat(action.packages, ", "))
    end
    local args = withPackages({ "-S", "--needed", "--noconfirm" }, action.packages)
    local ok, out = Tools.run(ctx, Tools.command(ctx, action.helper, args))
    if not ok then return false, "AUR install failed: " .. (out or "") end
    return true, "built " .. #action.packages .. " AUR package(s)"
  end
  return false, "unknown pacman action: " .. tostring(action.op)
end

--- The cache file for an exact version, if the machine still has it.
-- `/var/cache/pacman/pkg` keeps what it downloaded, so a version that was
-- installed before is usually still there -- and a version that was only ever
-- in the mirrors is not. Returns nil when it cannot be found, which is the
-- answer rollback needs to be able to say out loud.
function M.cachedFile(ctx, name, version)
  if not (tostring(name):match("^[%w@%._+%-]+$") and tostring(version):match("^[%w@%._+%,:%-]+$")) then
    return nil
  end
  local dir = Tools.path(ctx, "/var/cache/pacman/pkg")
  local head = U.shellQuote(dir .. "/" .. name .. "-" .. version .. "-")
  local ok, out = Tools.query(ctx, "ls -1d " .. head .. "*.pkg.tar.* 2>/dev/null")
  if not ok then return nil end
  local first = out:match("^([^\n]+)")
  if not first then return nil end
  first = first:gsub("%s+$", "")
  if first == "" then return nil end
  return first
end

--- Reinstall exact versions from the cache (`pacman -U`). items is a list of
-- { name = , version = , file = }. Callers decide what is restorable; this
-- only runs the command.
function M.downgrade(ctx, items)
  local files = {}
  for _, it in ipairs(items) do files[#files + 1] = it.file end
  if #files == 0 then return true, "nothing to restore" end
  local cmd = pacman(ctx, withPackages({ "-U", "--noconfirm" }, files))
  if not cmd then
    return false, string.format("no pacman database in %s", tostring(ctx.rootDir))
  end
  local ok, out = Tools.run(ctx, cmd)
  if not ok then return false, "pacman -U failed: " .. (out or "") end
  return true, string.format("restored %d package version(s) from the cache", #files)
end

--- Package versions, recorded into each generation so a rollback has something
-- to aim at. Best effort: absent when pacman is absent.
function M.versions(ctx)
  local cmd = pacman(ctx, { "-Q" })
  if not cmd then return {} end
  local ok, out = Tools.query(ctx, cmd)
  if not ok then return nil end
  local versions = {}
  for line in out:gmatch("[^\n]+") do
    local name, version = line:match("^(%S+)%s+(%S+)$")
    if name then versions[name] = version end
  end
  return versions
end

return M
