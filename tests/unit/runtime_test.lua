-- lib/jiospidown/runtime.lua: one way to open the configuration's vendor hooks, helper-script
-- environment, doctor and probes. Every entry point's doctor must see the same vendor hooks
-- (bug 1: `jiospidown setup` and jiospidownd's setup mode used to pass none).
local T = ...
local RTM = require "jiospidown.runtime"

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

T.test("runtime: vendor hooks, vcall, scriptenv", function()
  package.loaded["jiospidown.vendor.test_a"] = { cap = "a", firmware = function() return nil end, crash_where = function() return "pstore", 2 end }
  package.loaded["jiospidown.vendor.test_b"] = { cap = "b", firmware = function() return "Vendor 1.0" end }
  local rt = RTM.open("/base", { cfg = { vendor = { "jiospidown.vendor.test_a", "jiospidown.vendor.test_b", "jiospidown.vendor.missing" },
                                         run_dir = "/tmp/jiospidown", data_dir = "/base/data" } })
  T.eq(#rt.vendor, 2, "a module that does not load is left out")
  T.eq(rt.vcall("firmware"), "Vendor 1.0", "the first hook that answers")
  local w, n = rt.vcall("crash_where"); T.eq(w, "pstore"); T.eq(n, 2)
  T.eq(rt.vcall("nobody"), nil)
  T.eq(rt.scriptenv, "")
  T.eq(RTM.scriptenv({ run_dir = "/x/run", data_dir = "/srv/jiospidown" }, "/base"), "JIOSPIDOWN_RUN=/x/run JIOSPIDOWN_DATA=/srv/jiospidown ")
  package.loaded["jiospidown.vendor.test_a"], package.loaded["jiospidown.vendor.test_b"] = nil, nil
end)

T.test("runtime: probe() builds a probe after the probes it reads (adblock after dns after dns_setup)", function()
  local d = T.tmpdir()
  os.execute("mkdir -p " .. q(d .. "/run"))
  T.writef(d .. "/run/doctor.json", '{"probes":{"dns_setup":"dnsmasq_uci","dns":"dns_dnsmasq","adblock":"adblock_hosts","fw":"fw_nft"}}')
  local rt = RTM.open(d, { cfg = { run_dir = d .. "/run", data_dir = d .. "/data", base = d, profile = "generic" } })
  local ab = rt:probe("adblock")
  T.ok(type(ab) == "table", "adblock_hosts")
  T.ok(rt.built.dns and rt.built.dns_setup, "its dependencies were built first")
  T.eq(rt:probe("dns"), rt.built.dns, "built once")
  T.ok(rt:probe("fw"), "fw")
  os.execute("rm -rf " .. q(d))
end)

-- every entry point that runs the doctor, with a stand-in doctor (LUA_INIT) that reports which
-- vendor modules it was given: the CLI's `jiospidown doctor`, `jiospidown setup` (setup_cli.lua, the
-- wizard's detection without a browser), the test harness, and runtime:doctor() in-process
-- (jiospidownd's collector and setup mode both call it)
T.test("runtime: every entry point's doctor sees the same vendor hooks (bug 1)", function()
  local d = T.tmpdir()
  T.writef(d .. "/jiospidown.conf", "config jiospidown 'main'\n\toption profile 'jiorouter-ax6000'\n\toption run_dir '" .. d .. "/run'\n\toption data_dir '" .. d .. "/data'\n"
    .. "\toption config_version '1'\n\nconfig setup 'setup'\n\toption state 'new'\n")
  os.execute("mkdir -p " .. q(d .. "/run") .. " " .. q(d .. "/data") .. " && cp -R " .. q(T.ROOT .. "/router/lib") .. " " .. q(d .. "/lib"))
  local spy = [[package.preload["jiospidown.doctor"] = function() return { V = 1, run = function(ctx)
    local c = {} for _, v in ipairs(ctx.vendor or {}) do c[#c + 1] = v.cap or "-" end
    io.stderr:write("SPY vendor=" .. table.concat(c, ",") .. " vcall=" .. type(ctx.vcall) .. "\n")
    return { v = 1, checks = {}, router = { profile = {} }, vendor = c, probes = {} }, {} end, text = function() return "" end } end]]
  local env = "LUA_INIT=" .. q(spy) .. " JIOSPIDOWN_BASE=" .. q(d) .. " "
  local cli = "lua " .. q(T.ROOT .. "/router/cli.lua")
  local runs = {
    cli = T.sh("cd " .. q(d) .. " && " .. env .. cli .. " doctor --json 2>&1"),
    setup = T.sh("cd " .. q(d) .. " && " .. env .. cli .. " setup --print-defaults 2>&1"),
    harness = T.sh(env .. "JIOSPIDOWN_RUN=" .. q(d .. "/run") .. " lua " .. q(T.ROOT .. "/tests/harness/doctor.lua") .. " 2>&1"),
  }
  local cfg = require("jiospidown.config").load({ base = d })
  local seen = {}
  package.loaded["jiospidown.doctor"] = { run = function(ctx) for _, v in ipairs(ctx.vendor) do seen[#seen + 1] = v.cap or "-" end; return {}, {} end }
  RTM.open(d, { cfg = cfg }):doctor()
  package.loaded["jiospidown.doctor"] = nil
  local want = "SPY vendor=" .. table.concat(seen, ",") .. " vcall=function"
  for name, out in pairs(runs) do T.ok(out:find(want, 1, true), name .. ": " .. out:sub(1, 300)) end
  os.execute("rm -rf " .. q(d))
end)
