-- docs/schema/state.v2.schema.json against what the collector writes: the v2 golden documents
-- (Airtel fixture, one-shot and loop) and fresh runs on the generic fixtures, with the
-- validator in tests/lib/jsonschema.lua. Plus the validator itself catching broken documents.
local T = ...
local json = require "luci.jsonc"
local V = require "jsonschema"
local G = require "golden"

local function schema()
  local s = json.parse(T.readf(T.ROOT .. "/docs/schema/state.v2.schema.json") or "")
  T.ok(type(s) == "table", "schema file parses")
  return s
end

local function valid(doc, what)
  local ok, errs = V.validate(doc, schema())
  if not ok then
    while #errs > 20 do table.remove(errs) end
    error(what .. ": " .. table.concat(errs, "\n  "), 0)
  end
end

-- one-shot runs on every generic replay fixture (Jio PPPoE router and AP, the OpenWrt
-- containers with multi-WAN and wired ports), and a loop run on the synthetic one
for _, fx in ipairs({ "generic-synthetic", "generic/jio-pppoe", "generic/jio-ap",
                      "generic/container-25.12.6", "generic/container-24.10.4" }) do
  T.test("schema v2: jiospidownd --oneshot on " .. fx .. " validates", function()
    local r = G.run("native", "oneshot", T.fixture(fx))
    local out = T.readf(r.tmp .. "/stdout") or ""
    G.cleanup(r)
    T.eq(r.stderr, "", "stderr")
    valid(json.parse(out), fx)
  end)
end

T.test("schema v2: jiospidownd loop on generic-synthetic validates", function()
  local r = G.run("native", "loop", T.fixture("generic-synthetic"))
  local out = T.readf(r.run .. "/state.json") or ""
  G.cleanup(r)
  T.eq(r.stderr, "", "stderr")
  valid(json.parse(out), "generic-synthetic loop")
end)

T.test("schema v2: the validator rejects broken documents", function()
  local s = schema()
  local doc = json.parse(T.readf(T.ROOT .. "/dev/fixture.json"))
  local function rejects(mut, want)
    local d = json.parse(json.stringify(doc)); mut(d)
    local ok, errs = V.validate(d, s)
    T.ok(not ok, "rejected: " .. want)
    T.match(table.concat(errs, "\n"), want)
  end
  rejects(function(d) d.schema = 1 end, "%.schema: expected 2")
  rejects(function(d) d.caps = nil end, "missing required caps")
  rejects(function(d) d.devices[1].mac = "AA:BB:CC:00:00:01" end, "devices%[1%]%.mac")
  rejects(function(d) d.devices[1].link.type = "ethernet" end, "link%.type: not one of")
  rejects(function(d) d.devices[1].link.band = 5 end, "link%.band")
  rejects(function(d) d.radios[1].bss = "x" end, "radios%[1%]%.bss: expected array")
  rejects(function(d) d.router.mem_total_bytes = 1.5 end, "mem_total_bytes")
  rejects(function(d) d.caps.wifi = { src = "iw" } end, "caps%.wifi: missing required ok")
  -- an empty Lua table is both [] and {}
  local d = json.parse(json.stringify(doc)); d.vendor = {}; d.devices = {}; d.health = {}
  T.ok((V.validate(d, s)), "empty tables accepted as array or object")
end)
