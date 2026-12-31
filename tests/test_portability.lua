-- Portability guard.
--
-- Not every Lua 5.4 build treats a `for` variable as an ordinary local:
-- some make it read-only, and assigning to it is a hard error ("attempt to
-- assign to const variable 'line'") the moment the module is loaded. Our
-- reference interpreter is permissive here, so the rule is enforced by a
-- source scan instead of by a runtime test.

local H = require("harness")

local function sources()
  local list = {}
  local pipe = io.popen("cd " .. ("'" .. H.REPO .. "'") .. " && git ls-files '*.lua'")
  if pipe then
    for path in pipe:lines() do
      if path ~= "" and not path:match("^tests/") then list[#list + 1] = path end
    end
    pipe:close()
  end
  return list
end

--- Yield (lineNumber, variableName, declaredAtLine) for every assignment to a
-- variable declared by an enclosing `for`.
local function loopVariableAssignments(text)
  local hits = {}
  local open = {}   -- { indent, names, line }
  local number = 0
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    number = number + 1

    -- close loops we have visually left (a dedent to or past their indent)
    local indent = #(line:match("^(%s*)") or "")
    local stripped = line:gsub("^%s+", "")
    for i = #open, 1, -1 do
      local loop = open[i]
      if stripped ~= "" and indent <= loop.indent
        and not stripped:match("^end%f[%W]") and not stripped:match("^else")
        and not stripped:match("^elseif") and not stripped:match("^}") then
        table.remove(open, i)
      end
    end

    local head = line:match("^%s*for%s+([%w_,%s]+)%s+in%f[%W]")
      or line:match("^%s*for%s+([%w_,%s]+)%s*=")
    if head then
      local names = {}
      for name in head:gmatch("[%w_]+") do names[name] = true end
      table.insert(open, { indent = indent, names = names, line = number })
    end

    local target = line:match("^%s*([%a_][%w_]*)%s*=[^=]")
    if target then
      for _, loop in ipairs(open) do
        if loop.names[target] and loop.line ~= number then
          hits[#hits + 1] = { line = number, name = target, at = loop.line }
        end
      end
    end
  end
  return hits
end

H.describe("portability", function()
  H.it("never assigns to a for-loop variable", function()
    local offenders = {}
    for _, path in ipairs(sources()) do
      local f = io.open(H.REPO .. "/" .. path, "r")
      if f then
        local text = f:read("a")
        f:close()
        for _, hit in ipairs(loopVariableAssignments(text)) do
          offenders[#offenders + 1] = string.format("%s:%d assigns '%s' (for at %d)",
            path, hit.line, hit.name, hit.at)
        end
      end
    end
    H.eq(#offenders, 0, table.concat(offenders, "\n"))
  end)

  H.it("the scanner catches the pattern it is meant to catch", function()
    local sample = [[
      for line in text:gmatch("[^\n]+") do
        line = line:gsub("%s+$", "")
        use(line)
      end
    ]]
    local hits = loopVariableAssignments(sample)
    H.eq(#hits, 1)
    H.eq(hits[1].name, "line")

    local clean = [[
      for raw in text:gmatch("[^\n]+") do
        local line = raw:gsub("%s+$", "")
        use(line)
      end
    ]]
    H.eq(#loopVariableAssignments(clean), 0)

    -- a shadowing local is fine, and so is a loop variable of an outer scope
    local shadow = [[
      local line = "outer"
      for _ in pairs({}) do
        line = "reassigned outside the loop's variable"
      end
    ]]
    H.eq(#loopVariableAssignments(shadow), 0)
  end)
end)
