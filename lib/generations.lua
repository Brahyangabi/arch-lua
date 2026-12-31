-- lib/generations.lua -- the applied-state history.
--
-- One JSON file per apply under <stateDir>/generations/NNNN.json. A generation
-- records what was desired, what was actually done, and the package versions at
-- the time, so a later rollback has something to aim at and `arch-lua diff` has
-- a baseline.
--
-- The files are timestamp-free where it matters (the manifest inside is
-- byte-identical to `plan --json`), so two applies of the same profile in the
-- same state produce the same manifest hash.

local Json = require("lib.json")
local Tools = require("lib.tools")
local U = require("lib.util")

local M = {}

M.SCHEMA = 1

function M.dir(ctx, stateDir)
  return stateDir .. "/generations"
end

--- List generation numbers found on disk, ascending.
function M.list(ctx, stateDir)
  local dir = Tools.path(ctx, M.dir(ctx, stateDir))
  local ok, out = Tools.query(ctx, "ls -1 " .. U.shellQuote(dir) .. " 2>/dev/null")
  if not ok then return {} end
  local numbers = {}
  for name in out:gmatch("[^\n]+") do
    local n = name:match("^(%d+)%.json$")
    if n then numbers[#numbers + 1] = tonumber(n) end
  end
  table.sort(numbers)
  return numbers
end

function M.path(ctx, stateDir, n)
  return string.format("%s/%04d.json", M.dir(ctx, stateDir), n)
end

function M.nextNumber(ctx, stateDir)
  local numbers = M.list(ctx, stateDir)
  if #numbers == 0 then return 1 end
  return numbers[#numbers] + 1
end

function M.read(ctx, stateDir, n)
  local content = Tools.readFile(ctx, M.path(ctx, stateDir, n))
  if not content then return nil end
  local ok, decoded = pcall(Json.decode, content)
  if not ok then return nil end
  return decoded
end

--- The most recent generation, optionally only complete ones.
function M.latest(ctx, stateDir, onlyComplete)
  local numbers = M.list(ctx, stateDir)
  for i = #numbers, 1, -1 do
    local gen = M.read(ctx, stateDir, numbers[i])
    if gen and (not onlyComplete or gen.complete) then return gen end
  end
  return nil
end

--- Write a generation. Returns the generation number.
function M.write(ctx, stateDir, gen)
  local n = gen.generation or M.nextNumber(ctx, stateDir)
  gen.schema = M.SCHEMA
  gen.generation = n
  local path = M.path(ctx, stateDir, n)
  local ok, err = Tools.writeAbs(Tools.path(ctx, path),
    Json.encode(gen, { indent = 2 }) .. "\n")
  if not ok then
    error("arch-lua: cannot write generation " .. path .. ": " .. tostring(err), 0)
  end
  return n, path
end

return M
