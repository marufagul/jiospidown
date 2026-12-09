-- match(got, want) -> nil, or "path: what differs". The contract examples' reply patterns
-- (tests/contract/README.md); dev/contract_test.py has the same rules in Python.
--   "<string>" "<number>" "<bool>" "<object>" "<array>" "<any>"   a value of that type
--   { "<each>": p }        an array (maybe empty) whose every element matches p
--   [ a, b ]               an array of exactly these
--   { k: p, ... }          an object with exactly these keys; with "...": true, others may follow
--   anything else          equal
-- JSON null is not compared (luci.jsonc drops it), and an empty object and an empty array are
-- the same (Lua cannot tell them apart; docs/schema.md).
local M = {}
local TYPE = { ["<string>"] = "string", ["<number>"] = "number", ["<bool>"] = "boolean", ["<object>"] = "table", ["<array>"] = "table" }

local function show(v) return type(v) == "string" and ("%q"):format(v) or tostring(v) end
local function isarray(t) return t[1] ~= nil end

function M.match(got, want, path)
  path = path or "$"
  if want == "<any>" then return got == nil and (path .. ": missing") or nil end
  if TYPE[want] then
    if type(got) ~= TYPE[want] then return path .. ": want " .. want .. ", got " .. show(got) end
    if want == "<array>" and next(got) ~= nil and not isarray(got) then return path .. ": want an array" end
    return nil
  end
  if type(want) ~= "table" then
    if got ~= want then return path .. ": want " .. show(want) .. ", got " .. show(got) end
    return nil
  end
  if type(got) ~= "table" then return path .. ": want " .. (isarray(want) and "an array" or "an object") .. ", got " .. show(got) end
  if want["<each>"] ~= nil then
    if next(got) ~= nil and not isarray(got) then return path .. ": want an array" end
    for i, v in ipairs(got) do local e = M.match(v, want["<each>"], path .. "[" .. i .. "]"); if e then return e end end
    return nil
  end
  if isarray(want) then
    if #got ~= #want then return path .. ": want " .. #want .. " elements, got " .. #got end
    for i, v in ipairs(want) do local e = M.match(got[i], v, path .. "[" .. i .. "]"); if e then return e end end
    return nil
  end
  local keys = {}
  for k in pairs(want) do if k ~= "..." then keys[#keys + 1] = k end end
  table.sort(keys)
  for _, k in ipairs(keys) do local e = M.match(got[k], want[k], path .. "." .. k); if e then return e end end
  if want["..."] ~= true then
    local extra = {}
    for k in pairs(got) do if want[k] == nil then extra[#extra + 1] = tostring(k) end end
    table.sort(extra)
    if #extra > 0 then return path .. ": unexpected " .. table.concat(extra, ", ") end
  end
  return nil
end

return M
