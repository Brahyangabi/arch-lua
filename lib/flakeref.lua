-- lib/flakeref.lua -- `path#host` selectors, the way `--flake .#desktop` works.
--
-- Accepted forms:
--   .#desktop          repo in the current directory, host "desktop"
--   #desktop           same thing
--   /srv/arch-lua#web  absolute repo, host "web"
--   ../cfg             repo in ../cfg, its default host
--   (nothing)          repo found by walking up from the cwd
--
-- This is deliberately only the *reference* part of a flake: pointing at a
-- repository and picking one of its outputs. Remote refs (`github:...#host`)
-- need a fetcher, which the roadmap puts behind the inputs/lock mechanism.

local U = require("lib.util")

local M = {}

--- Split "path#host" into its parts. Errors on more than one '#'.
function M.parse(spec)
  if spec == nil then return { path = nil, host = nil } end
  if type(spec) ~= "string" then
    U.errorf(3, "arch-lua: flake reference must be a string, got %s", type(spec))
  end
  local first = spec:find("#", 1, true)
  if not first then
    return { path = (spec ~= "" and spec or nil), host = nil }
  end
  if spec:find("#", first + 1, true) then
    U.errorf(3, "arch-lua: flake reference '%s' has more than one '#'", spec)
  end
  local path = spec:sub(1, first - 1)
  local host = spec:sub(first + 1)
  if host == "" then
    U.errorf(3, "arch-lua: flake reference '%s' selects no host after '#'", spec)
  end
  if not host:match("^[%w_%-%.]+$") then
    U.errorf(3, "arch-lua: flake reference '%s' has an invalid host name '%s'", spec, host)
  end
  return { path = (path ~= "" and path or "."), host = host }
end

--- Set of hosts named on the command line, refusing to guess between them.
-- Returns the chosen host (or nil) after checking for contradictions.
function M.pickHost(ref, flagHost)
  local fromRef = ref and ref.host or nil
  if fromRef and flagHost and fromRef ~= flagHost then
    U.errorf(3,
      "arch-lua: two different hosts were requested: '%s' (from the flake reference) " ..
      "and '%s' (from --host)", fromRef, flagHost)
  end
  return fromRef or flagHost
end

return M
