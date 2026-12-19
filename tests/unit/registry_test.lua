-- The supported-router registry (plan 16.11): every profile's registry fields, `extends`,
-- declarative match rules, profile detection from /tmp/sysinfo, the doctor's confidence for a
-- registry-only profile, and docs/hardware.md being what dev/gen-hardware.lua writes.
local T = ...
local json = require "luci.jsonc"
local G2 = require "golden2"
local C = require "jiospidown.config"
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local FEATURES = { ok = true, none = true, auto = true, expected = true, estimated = true, ["list-only"] = true,
                   ["to-measure"] = true, ["ok+vendor"] = true, ["ok-sw-offload"] = true, untested = true }
local INSTALL = { apk = true, ipk = true, tarball = true }

T.test("registry: every profile has its registry fields", function()
  local ids = {}
  for _, id in ipairs(C.PROFILES) do ids[#ids + 1] = id end
  ids[#ids + 1] = "generic"
  for _, id in ipairs(ids) do
    local p = C.profile(id)
    T.ok(p, id .. " loads")
    T.eq(p.id, id, "id matches the file")
    T.ok(type(p.name) == "string" and p.name ~= "", id .. ": name")
    T.ok(type(p.match) == "function" or type(p.match) == "table", id .. ": match")
    T.ok(type(p.status) == "string", id .. ": status")
    T.ok(type(p.firmware) == "table" and (p.firmware.openwrt or p.firmware.vendor), id .. ": firmware")
    for _, i in ipairs(p.install or {}) do T.ok(INSTALL[i], id .. ": install " .. tostring(i)) end
    T.ok(#(p.install or {}) > 0, id .. ": install methods")
    for k, v in pairs(p.features or {}) do T.ok(FEATURES[v], id .. ": feature " .. k .. " = " .. tostring(v)) end
    for _, t in ipairs(p.tested or {}) do
      T.ok(t.firmware and t.by and t.date and t.status, id .. ": tested entry has firmware, by, date, status")
    end
    if p.firmware.openwrt then T.match(p.firmware.openwrt, "^>=%d+%.%d+$", id .. ": firmware.openwrt") end
  end
end)

T.test("registry: extends merges the base profile key by key", function()
  local j = C.profile("jiorouter-ax6000")
  T.same(j.quirks.klog_keep, { "anic", "Oops" }, "quirks from generic")
  T.same(j.vendor, {}, "no vendor modules")
  T.same(j.probes, {}, "no pins")
  T.eq(j.board.soc, "MediaTek MT7986A")
  T.eq(type(j.match), "table", "its own match rules, not generic's catch-all")
  T.eq(C.profile("generic").name, "Any other OpenWrt router", "the base is not changed")
end)

T.test("registry: declarative match rules", function()
  local rules = { { board_name = "jiorouter,ax6000-jidu6j01" }, { board_name = "jiorouter,ax6000-jidu6101" }, { model = "^JioRouter AX6000" }, { target = "^x86/", model = "QEMU" } }
  T.eq(C.match_rules(rules, { board_name = "jiorouter,ax6000-jidu6j01" }), "board_name")
  T.eq(C.match_rules(rules, { board_name = "jiorouter,ax6000-jidu6101" }), "board_name")
  T.eq(C.match_rules(rules, { board_name = "jiorouter,ax6000-jidu6101-x" }), nil, "board_name is exact")
  T.eq(C.match_rules(rules, { model = "JioRouter AX6000 JIDU6J01" }), "model")
  T.eq(C.match_rules(rules, { target = "x86/64" }), nil, "every key of a rule set must match")
  T.eq(C.match_rules(rules, { target = "x86/64", model = "QEMU Standard PC" }), "model")
  T.eq(C.match_rules({}, { model = "x" }), nil)
end)

-- a copy of the Jio fixture with the files OpenWrt writes at boot, so config.lua can see the board
local function jio_with_sysinfo(board)
  local d = T.tmpdir()
  os.execute("cp -R " .. q(T.fixture("generic/jio-pppoe")) .. "/. " .. q(d) .. "/ && mkdir -p " .. q(d .. "/fs/tmp/sysinfo"))
  T.writef(d .. "/fs/tmp/sysinfo/board_name", (board or "jio,jidu6101") .. "\n")
  T.writef(d .. "/fs/tmp/sysinfo/model", "JioRouter AX6000\n")
  return d
end

T.test("registry: JioRouter AX6000 profile detected across variants", function()
  local d = jio_with_sysinfo("jiorouter,ax6000-jidu6j01")
  local out, err = G2.doctor(d)
  T.eq(err, "", "stderr")
  local r = json.parse(out)
  T.eq(r.router.profile.id, "jiorouter-ax6000")
  T.eq(r.router.profile.name, "JioRouter AX6000 (JIDU6101 / JIDU6J01 / JIDU6401)")
  T.eq(r.router.profile.matched_by, "board_name")
  T.eq(r.router.profile.confidence, "exact")
  for _, c in ipairs(r.checks) do
    if c.id == "capture.tool" then T.eq(c.fix.cmd, "apk add tcpdump-mini", "OpenWrt package fixes") end
  end
  os.execute("rm -rf " .. q(d))
  -- without the boot files the same router is generic, and the registry's family entry speaks for it
  -- Qualcomm IPQ JIDU6101 vs MediaTek Filogic JIDU6101 must not collide
  T.eq(C.match_rules(C.profile("jiorouter-ipq").match, { board_name = "jio,jidu6101", target = "qualcommax/ipq50xx" }), "board_name")
  T.eq(C.match_rules(C.profile("jiorouter-ipq").match, { board_name = "jio,jidu6101", target = "mediatek/filogic" }), nil)
  local g = json.parse((G2.doctor(T.fixture("generic/jio-pppoe"))))
  T.eq(g.router.profile.id, "generic"); T.eq(g.router.profile.confidence, "family")
  local c = json.parse((G2.doctor(T.fixture("generic/container-25.12.6"))))
  T.eq(c.router.profile.id, "generic"); T.eq(c.router.profile.confidence, "generic", "armsr: no registry family")
end)

T.test("registry: exact needs a tested entry for this firmware family", function()
  local sys = require "jiospidown.sys"
  local D = require "jiospidown.doctor"
  sys.setup({ replay = T.fixture("generic/jio-pppoe"), own = {} })
  local function conf(tested, openwrt)
    local P = { id = "x-test", name = "X", match = {}, extends = "generic", tested = tested, firmware = { openwrt = openwrt } }
    return D.identity({ P = P, profile = "x-test", src = { profile = "config" } }, nil).profile.confidence
  end
  T.eq(conf({ { firmware = "OpenWrt 25.12.6", by = "t", date = "2027-01", status = "works" } }, ">=25.12"), "exact")
  T.eq(conf({ { firmware = "OpenWrt 24.10.4", by = "t", date = "2027-01", status = "works" } }, ">=24.10"), "family", "other release")
  T.eq(conf({ { firmware = "OpenWrt 25.12.6", by = "t", date = "2027-01", status = "broken" } }, ">=25.12"), "family", "not working")
  T.eq(conf({}, ">=25.12"), "family")
  T.eq(conf({ { firmware = "V1.0", by = "t", date = "2027-01", status = "works" } }, nil), "exact", "vendor firmware: any entry")
  sys.setup({})
end)

T.test("registry: docs/hardware.md is generated from the profiles and up to date", function()
  local o = T.sh("lua " .. q(T.ROOT .. "/dev/gen-hardware.lua") .. " --check 2>&1; echo rc=$?")
  T.match(o, "up to date", o)
  T.match(o, "rc=0")
  local md = T.readf(T.ROOT .. "/docs/hardware.md")
  for _, id in ipairs(C.PROFILES) do T.ok(md:find(C.profile(id).name, 1, true), "listed: " .. id) end
  T.ok(not md:find("openwrt.rohitm", 1, true), "nothing owner-specific")
end)
