-- tests/run.lua -- discover and run tests/test_*.lua
local function thisDir()
  local src = debug.getinfo(1, "S").source:sub(2)
  return src:match("^(.*)/[^/]*$") or "."
end

local dir = thisDir()
local repo = dir:match("^(.*)/[^/]*$") or "."

package.path = table.concat({
  repo .. "/?.lua",
  repo .. "/lib/?.lua",
  dir .. "/?.lua",
  package.path,
}, ";")

local H = require("harness")

-- absolute paths, so subprocess tests work no matter how the runner was invoked
local function absolute(p)
  if p:sub(1, 1) == "/" then return p end
  local pipe = io.popen("cd '" .. p .. "' 2>/dev/null && pwd")
  if not pipe then return p end
  local out = pipe:read("a")
  pipe:close()
  out = (out or ""):gsub("%s+$", "")
  return out ~= "" and out or p
end

H.TESTS = absolute(dir)
H.REPO = absolute(repo)

-- interpreter used by the CLI tests
H.LUA = arg[-1] or "lua"

local pipe = assert(io.popen("ls " .. dir .. "/test_*.lua"))
local files = {}
for line in pipe:lines() do files[#files + 1] = line end
pipe:close()
table.sort(files)

if #files == 0 then
  io.write("no tests found\n")
  os.exit(1)
end

for _, path in ipairs(files) do
  dofile(path)
end

io.write(string.format("ran %d test files\n", #files))
os.exit(H.run())
