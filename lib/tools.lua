-- lib/tools.lua -- the only place that shells out.
--
-- Everything the reconciler does to the system goes through a context object
-- created here, which carries three things:
--
--   rootDir   a prefix for every path. "/" on a real machine, a directory in
--             tests and in `--root-dir` rehearsals.
--   toolPath  an optional directory to put first on PATH. This is how the test
--             suite supplies fake pacman/systemctl/useradd without mocking Lua.
--   dryRun    when set, commands are returned but never executed.
--
-- Keeping every fork in one file is what makes `apply` testable on a machine
-- that is not Arch: the sandbox has no pacman, but it can run the whole
-- pipeline against a fake root and a fake pacman that logs its arguments.

local U = require("lib.util")

local M = {}

--- Create a context.
-- opts = { rootDir, toolPath, dryRun, log }
function M.new(opts)
  opts = opts or {}
  local rootDir = opts.rootDir or "/"
  rootDir = U.normalizePath(rootDir)
  local ctx = {
    rootDir = rootDir,
    toolPath = opts.toolPath,
    dryRun = opts.dryRun or false,
    log = opts.log or function() end,
    commands = {},  -- every mutating command issued, in order (also in dryRun mode)
    queries = {},   -- every read-only command issued
    warnings = {},
  }
  return ctx
end

function M.warn(ctx, fmt, ...)
  local msg = string.format(fmt, ...)
  ctx.warnings[#ctx.warnings + 1] = msg
  ctx.log("warning: " .. msg)
end

--- Prefix an absolute path with the context's root.
function M.path(ctx, p)
  if ctx.rootDir == "/" then return p end
  if p == "/" then return ctx.rootDir end
  return ctx.rootDir .. p
end

--- True when we are operating on the real root.
function M.isRealRoot(ctx)
  return ctx.rootDir == "/"
end

--- Put the context's tool directory first on PATH for an arbitrary command.
function M.prefix(ctx, cmd)
  if ctx.toolPath and ctx.toolPath ~= "" then
    return "PATH=" .. U.shellQuote(ctx.toolPath) .. ":$PATH " .. cmd
  end
  return cmd
end

--- Build a command string: optional PATH prefix, program, quoted arguments.
function M.command(ctx, program, args)
  local parts = {}
  if ctx.toolPath and ctx.toolPath ~= "" then
    parts[#parts + 1] = "PATH=" .. U.shellQuote(ctx.toolPath) .. ":$PATH"
  end
  parts[#parts + 1] = program
  for _, a in ipairs(args or {}) do
    parts[#parts + 1] = U.shellQuote(a)
  end
  return table.concat(parts, " ")
end

--- Run a command string. Returns ok, output.
function M.run(ctx, cmd)
  ctx.commands[#ctx.commands + 1] = cmd
  if ctx.dryRun then
    ctx.log("would run: " .. cmd)
    return true, ""
  end
  ctx.log("run: " .. cmd)
  local pipe = io.popen(cmd .. " 2>&1")
  if not pipe then return false, "could not spawn: " .. cmd end
  local out = pipe:read("a") or ""
  local ok = pipe:close()
  return ok and true or false, out
end

--- Run a read-only command. Unlike run(), this always executes: `plan` must
-- still see the real system state even though it may not change anything.
function M.query(ctx, cmd)
  ctx.queries[#ctx.queries + 1] = cmd
  local pipe = io.popen(cmd .. " 2>&1")
  if not pipe then return false, "could not spawn: " .. cmd end
  local out = pipe:read("a") or ""
  local ok = pipe:close()
  return ok and true or false, out
end

-- Filesystem helpers (Lua only, no forks) ---------------------------------

function M.readFile(ctx, absPath)
  local f = io.open(M.path(ctx, absPath), "rb")
  if not f then return nil end
  local content = f:read("a")
  f:close()
  return content
end

function M.fileExists(ctx, absPath)
  local f = io.open(M.path(ctx, absPath), "rb")
  if f then
    f:close()
    return true
  end
  return false
end

function M.dirExists(ctx, absPath)
  -- io.open on a directory succeeds on Linux, so probe by reading
  local ok = os.execute("test -d " .. U.shellQuote(M.path(ctx, absPath)))
  return ok and true or false
end

--- mkdir -p on a literal, already-prefixed path.
function M.mkdirAbs(full)
  local ok, _, code = os.execute("mkdir -p " .. U.shellQuote(full))
  if code ~= 0 and ok ~= true then return false, "mkdir -p failed for " .. full end
  return true
end

function M.mkdirp(ctx, absPath)
  return M.mkdirAbs(M.path(ctx, absPath))
end

--- Write a literal path, creating parents. Temp file + rename, so a partial
-- write never leaves a truncated config behind.
function M.writeAbs(full, content, mode)
  local dir = full:match("^(.*)/[^/]*$")
  if dir and dir ~= "" then
    local ok, err = M.mkdirAbs(dir)
    if not ok then return false, err end
  end
  local tmp = full .. ".arch-lua-tmp"
  local f, err = io.open(tmp, "wb")
  if not f then return false, tostring(err) end
  f:write(content)
  f:close()
  local ok, out = os.rename(tmp, full)
  if not ok then
    os.remove(tmp)
    return false, "rename failed: " .. tostring(out)
  end
  if mode then
    local okChmod, _, code = os.execute("chmod " .. U.shellQuote(mode) .. " " .. U.shellQuote(full))
    if code ~= 0 then return false, "chmod failed for " .. full end
    if okChmod == nil then return false, "chmod failed for " .. full end
  end
  return true
end

function M.writeFile(ctx, absPath, content, mode)
  return M.writeAbs(M.path(ctx, absPath), content, mode)
end

function M.removeFile(ctx, absPath)
  local ok = os.remove(M.path(ctx, absPath))
  return ok and true or false
end

--- Remove a directory and everything under it.
-- Only used by `gc`, which builds the path from a generation number; the
-- caller is expected to have checked that the path is what it thinks it is.
function M.removeTree(ctx, absPath)
  local full = M.path(ctx, absPath)
  local ok, _, code = os.execute("rm -rf " .. U.shellQuote(full))
  if code ~= 0 then return false, "rm -rf failed for " .. full end
  return true
end

--- stat a path: returns { mode = "0644", owner = "root", group = "root" } or nil.
function M.stat(ctx, absPath)
  local ok, out = M.run(ctx, M.command(ctx, "stat",
    { "-c", "%a %U:%G", M.path(ctx, absPath) }))
  if not ok then return nil end
  local mode, owner, group = out:match("^%s*([0-7]+)%s+([^:%s]+):([^%s]+)")
  if not mode then return nil end
  if #mode == 3 then mode = "0" .. mode end
  return { mode = mode, owner = owner, group = group }
end

--- Can accounts be written into ctx.rootDir?
--
-- `useradd --root DIR` chroots, which needs uid 0; without it the command
-- fails with "unable to chroot", which is what a `--root-dir` rehearsal by a
-- normal user used to report as a failed action. A toolPath means the
-- operating system is simulated (tests, fake binaries), so the constraint does
-- not apply there.
function M.canWriteAccounts(ctx)
  if M.isRealRoot(ctx) then return true end
  if ctx.toolPath and ctx.toolPath ~= "" then return true end
  local ok, out = M.query(ctx, M.command(ctx, "id", { "-u" }))
  return ok and out:match("^%s*0%s*$") ~= nil
end

--- Is the effective uid 0 for this context? Only meaningful on a real root.
function M.canChown(ctx)
  if not M.isRealRoot(ctx) then return false end
  local ok, out = M.run(ctx, M.command(ctx, "id", { "-u" }))
  return ok and out:match("^%s*0%s*$") ~= nil
end

return M
