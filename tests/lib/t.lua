-- Minimal test helpers for tests/run.lua.
local T = { passed = 0, failed = 0, skipped = 0, file = "?" }

local function show(v, depth)
  depth = depth or 0
  if type(v) == "string" then return string.format("%q", v) end
  if type(v) ~= "table" or depth > 3 then return tostring(v) end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local o = {}
  for _, k in ipairs(keys) do o[#o + 1] = tostring(k) .. "=" .. show(v[k], depth + 1) end
  return "{" .. table.concat(o, ", ") .. "}"
end
T.show = show

local function deq(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k, v in pairs(a) do if not deq(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end
T.deq = deq

local function fail(msg, lvl) error(msg, (lvl or 1) + 2) end
function T.eq(got, want, what) if got ~= want then fail((what and what .. ": " or "") .. "expected " .. show(want) .. ", got " .. show(got)) end end
function T.ok(v, what) if not v then fail((what or "expected a true value") .. " (got " .. show(v) .. ")") end end
function T.same(got, want, what) if not deq(got, want) then fail((what and what .. ": " or "") .. "expected " .. show(want) .. "\n      got " .. show(got)) end end
function T.near(got, want, eps, what) if type(got) ~= "number" or math.abs(got - want) > (eps or 1e-9) then fail((what and what .. ": " or "") .. "expected ~" .. tostring(want) .. ", got " .. show(got)) end end
function T.match(s, pat, what) if type(s) ~= "string" or not s:find(pat) then fail((what and what .. ": " or "") .. "no match for " .. pat .. " in " .. show(s)) end end

function T.test(name, fn)
  local ok, err = pcall(fn)
  if ok then T.passed = T.passed + 1
  elseif type(err) == "table" and err.skip then
    T.skipped = T.skipped + 1; io.write("  skip  ", T.file, ": ", name, " (", err.skip, ")\n")
  else
    T.failed = T.failed + 1; io.write("  FAIL  ", T.file, ": ", name, "\n        ", tostring(err):gsub("\n", "\n        "), "\n")
  end
end
function T.skip(why) error({ skip = why }, 0) end
function T.fail_file(name, err) T.failed = T.failed + 1; io.write("  FAIL  ", name, " (load): ", tostring(err), "\n") end

-- helpers used by several test files
function T.readf(p) local f = io.open(p, "rb"); if not f then return nil end; local d = f:read("*a"); f:close(); return d end
function T.writef(p, d) local f = assert(io.open(p, "wb")); f:write(d); f:close() end
function T.sh(c) local f = io.popen(c); local d = f:read("*a"); f:close(); return d end
function T.tmpdir() return (T.sh("mktemp -d /tmp/jiospidown-test.XXXXXX"):gsub("%s+$", "")) end
function T.fixture(name) return T.ROOT .. "/tests/fixtures/" .. name end

return T
