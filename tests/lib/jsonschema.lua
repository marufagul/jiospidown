-- A small JSON Schema (draft 2020-12) validator for the tests: the subset that
-- docs/schema/state.v2.schema.json uses. Keywords: type, const, enum, properties, required,
-- additionalProperties, propertyNames, items, prefixItems, minItems, maxItems, minimum, maximum,
-- exclusiveMinimum, pattern, anyOf, allOf, $ref (to "#/$defs/<name>"). Annotations (title, description, $id, $schema)
-- are ignored; any other keyword is an error, so the schema cannot quietly outgrow the
-- validator.
-- Lua specifics (plan section 5.1): luci.jsonc turns an empty JSON object or array into the
-- same empty table, so an empty table passes as either; null becomes nil, so a null field is
-- the same as an absent one (both mean unknown), and "null" in a type list is satisfied by
-- absence only.
--   local ok, errs = V.validate(doc, schema)     errs = { "path: message", ... }
local M = {}

local KNOWN = {
  type = true, const = true, enum = true, properties = true, required = true, additionalProperties = true,
  items = true, prefixItems = true, minItems = true, maxItems = true, minimum = true, maximum = true,
  exclusiveMinimum = true, propertyNames = true,
  pattern = true, anyOf = true, allOf = true, ["$ref"] = true,
  title = true, description = true, ["$id"] = true, ["$schema"] = true, ["$defs"] = true,
}

-- JSON Schema patterns are ECMA regexes, which Lua patterns cannot express in general; the
-- ones the schema uses are checked by hand
local PATTERNS = {
  ["^[0-9a-f]{2}(:[0-9a-f]{2}){5}$"] = function(s) return s:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") ~= nil and s == s:lower() end,
  ["^\\d{4}-\\d{2}-\\d{2}$"] = function(s) return s:match("^%d%d%d%d%-%d%d%-%d%d$") ~= nil end,
}

local function kind(v)
  local t = type(v)
  if t == "table" then
    if next(v) == nil then return "empty" end
    local n = 0
    for _ in pairs(v) do n = n + 1 end
    if n == #v then return "array" end
    return "object"
  end
  if t == "number" then return v == math.floor(v) and "integer" or "number" end
  if t == "nil" then return "null" end
  return t   -- string, boolean
end

local function type_ok(want, k)
  if want == k then return true end
  if want == "number" and k == "integer" then return true end
  if k == "empty" and (want == "array" or want == "object") then return true end
  return false
end

local function deep_eq(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return a == b end
  for k, v in pairs(a) do if not deep_eq(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

local function show(v) return type(v) == "string" and ("%q"):format(v) or tostring(v) end

function M.validate(doc, root)
  local errs = {}
  local function err(path, msg) errs[#errs + 1] = (path == "" and "$" or path) .. ": " .. msg end

  local function check(v, s, path)
    if s == true or s == nil then return end
    if s == false then err(path, "not allowed"); return end
    for k in pairs(s) do if not KNOWN[k] then error("schema keyword not supported by tests/lib/jsonschema.lua: " .. k .. " at " .. path, 0) end end
    if s["$ref"] then
      local name = s["$ref"]:match("^#/%$defs/(.+)$")
      local target = name and root["$defs"] and root["$defs"][name]
      if not target then error("unresolved $ref " .. s["$ref"], 0) end
      check(v, target, path)
    end
    local k = kind(v)
    if s.type then
      local list = type(s.type) == "table" and s.type or { s.type }
      local ok = false
      for _, w in ipairs(list) do if type_ok(w, k) then ok = true; break end end
      if not ok then err(path, "expected " .. table.concat(list, "|") .. ", got " .. k); return end
    end
    if s.const ~= nil and not deep_eq(v, s.const) then err(path, "expected " .. show(s.const) .. ", got " .. show(v)) end
    if s.enum then
      local ok = false
      for i = 1, table.maxn(s.enum) do if s.enum[i] ~= nil and deep_eq(v, s.enum[i]) then ok = true; break end end
      -- a null member of the enum is satisfied by absence
      if v == nil then ok = true end
      if not ok then err(path, "not one of the allowed values: " .. show(v)) end
    end
    if s.allOf then for _, sub in ipairs(s.allOf) do check(v, sub, path) end end
    if s.anyOf then
      local ok = false
      for _, sub in ipairs(s.anyOf) do
        local n = #errs
        check(v, sub, path)
        if #errs == n then ok = true; break end
        for i = #errs, n + 1, -1 do errs[i] = nil end
      end
      if not ok then err(path, "matches none of anyOf") end
    end
    if v == nil then return end
    if (k == "integer" or k == "number") then
      if s.minimum and v < s.minimum then err(path, v .. " < minimum " .. s.minimum) end
      if s.exclusiveMinimum and v <= s.exclusiveMinimum then err(path, v .. " <= exclusiveMinimum " .. s.exclusiveMinimum) end
      if s.maximum and v > s.maximum then err(path, v .. " > maximum " .. s.maximum) end
    end
    if k == "string" and s.pattern then
      local f = PATTERNS[s.pattern]
      if not f then error("pattern not supported by tests/lib/jsonschema.lua: " .. s.pattern, 0) end
      if not f(v) then err(path, show(v) .. " does not match " .. s.pattern) end
    end
    if k == "object" or k == "empty" then
      -- after luci.jsonc parsing, null and absent look the same: a required member must be a
      -- real value (the schema only requires members that are never null)
      for _, r in ipairs(s.required or {}) do if v[r] == nil then err(path, "missing required " .. r) end end
      if k == "object" then
        for key, x in pairs(v) do
          local p = path .. "." .. tostring(key)
          if s.propertyNames then check(key, s.propertyNames, p .. " (name)") end
          local sub = s.properties and s.properties[key]
          if sub ~= nil then check(x, sub, p)
          elseif s.additionalProperties ~= nil then check(x, s.additionalProperties, p) end
        end
      end
    end
    if k == "array" or k == "empty" then
      local n = k == "array" and #v or 0
      if s.minItems and n < s.minItems then err(path, n .. " items < minItems " .. s.minItems) end
      if s.maxItems and n > s.maxItems then err(path, n .. " items > maxItems " .. s.maxItems) end
      for i = 1, n do
        local sub = s.prefixItems and s.prefixItems[i]
        if sub == nil then sub = s.items end
        check(v[i], sub, path .. "[" .. i .. "]")
      end
    end
  end

  check(doc, root, "")
  return #errs == 0, errs
end

return M
