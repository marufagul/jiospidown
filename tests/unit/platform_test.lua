-- lib/jiospidown/platform.lua: package manager and firmware kind, one answer for setup, the doctor
-- and remote access. Parsers on recorded output; adapters through the fake apk / opkg
-- (tests/fixtures/remote, tests/lib/sandbox.lua); the profile's firmware/install fields decide.
local T = ...
local PL = require "jiospidown.platform"
local SB = require "sandbox"

local function fake(files) return { exists = function(p) return files[p] == true end } end
local OPENWRT = { firmware = { openwrt = ">=24.10" }, install = { "apk", "ipk" } }
local VENDOR = { firmware = { vendor = "vendor firmware" }, install = { "tarball" } }

T.test("platform: apk simulate and query parsers", function()
  local list = PL.parse_apk_simulate("(1/2) Installing kmod-tun (6.12.112-r1)\n(2/2) Installing tailscale (1.104.6-r1)\nOK: 39.9 MiB in 145 packages\n")
  T.same(list, { { name = "kmod-tun", version = "6.12.112-r1" }, { name = "tailscale", version = "1.104.6-r1" } })
  local _, err = PL.parse_apk_simulate("ERROR: unable to select packages:\n  nope (no such package):\n")
  T.match(err, "unable to select")
  local q = PL.parse_apk_query(T.readf(T.fixture("remote/pm/apk-query.txt")))
  T.eq(q.tailscale.installed, 28356052); T.eq(q.tailscale.download, 10721976)
  T.eq(q["kmod-tun"].download, 26140)
end)

T.test("platform: opkg info parser", function()
  local i = PL.parse_opkg_info(T.readf(T.fixture("remote/pm/opkg-info.txt")))
  T.eq(i.tailscale.download, 8929132)
  T.same(i.tailscale.depends, { "libc", "ca-bundle", "kmod-tun" })
  T.eq(i.tailscale.installed, false)
  T.eq(i["kmod-tun"].depends[1], "kernel")
  local j = PL.parse_opkg_info("Package: tailscale\nVersion: 1\nStatus: install user installed\nSize: 5\n")
  T.eq(j.tailscale.installed, true)
end)

T.test("platform: the manager from the router, every apk path (bug 3), the firmware from the profile", function()
  for _, p in ipairs({ "/usr/bin/apk", "/sbin/apk", "/bin/apk" }) do
    T.eq(PL.open({ sys = fake({ [p] = true }), P = OPENWRT }).manager, "apk", p)
  end
  T.eq(PL.open({ sys = fake({ ["/bin/opkg"] = true }), P = OPENWRT }).manager, "opkg")
  T.eq(PL.open({ sys = fake({ ["/bin/apk"] = true, ["/bin/opkg"] = true }), P = OPENWRT }).manager, "apk", "apk first")
  local none = PL.open({ sys = fake({}), P = OPENWRT })
  T.eq(none.manager, "none"); T.eq(none.firmware, "vendor", "no package manager: nothing can be installed")
  -- a vendor profile never installs, whatever is on the router; a profile's install list counts
  local v = PL.open({ sys = fake({ ["/bin/opkg"] = true }), P = VENDOR })
  T.eq(v.manager, "none"); T.eq(v.firmware, "vendor"); T.eq(v:install_cmd("iw"), nil)
  T.eq(PL.open({ sys = fake({ ["/bin/opkg"] = true }), P = { firmware = { openwrt = ">=25.12" }, install = { "apk" } } }).manager, "none")
  T.eq(PL.open({ sys = fake({ ["/usr/bin/apk"] = true }) }).firmware, "openwrt", "no profile: generic")
  T.eq(PL.declared(VENDOR), "vendor"); T.eq(PL.declared(OPENWRT), "openwrt")
  -- every shipped profile declares its firmware the way platform reads it
  local C = require "jiospidown.config"
  for _, id in ipairs({ "generic", "jiorouter-ax6000", "openwrt-test-images" }) do T.eq(PL.declared(C.profile(id)), "openwrt", id) end
end)

T.test("platform: command lines from one place", function()
  local a = PL.open({ sys = fake({ ["/usr/bin/apk"] = true }), P = OPENWRT })
  local o = PL.open({ sys = fake({ ["/bin/opkg"] = true }), P = OPENWRT })
  T.eq(a:install_cmd({ "tcpdump-mini", "iw" }), "apk add tcpdump-mini iw"); T.eq(a:remove_cmd("iw"), "apk del iw")
  T.eq(o:install_cmd("iw"), "opkg install iw"); T.eq(o:remove_cmd("iw"), "opkg remove iw")
  T.eq(PL.install_cmd("opkg", "tailscale"), "opkg install tailscale")
  T.ok(not pcall(a.install_cmd, a, "iw; reboot"), "package names only")
end)

T.test("platform: dry runs through the fake apk and opkg (one size factor)", function()
  for _, pm in ipairs({ "apk", "opkg" }) do
    local sb = SB.new(T, { pm = pm })
    local ok, err = pcall(function()
      local p = PL.open({ sys = sb.sys })
      T.eq(p.manager, pm)
      local r = p:dry_run("tailscale")
      T.eq(r.manager, pm); T.eq(r.packages[#r.packages].name, pm == "apk" and "tailscale" or r.packages[#r.packages].name)
      if pm == "opkg" then T.ok(r.estimated); T.eq(r.installed_bytes, r.download_bytes * PL.OPKG_SIZE_FACTOR) end
      T.eq(p:installed("tailscale"), false)
      p:install("tailscale")
      T.eq(p:installed("tailscale"), true)
      T.ok(p:dry_run("tailscale").already)
      p:remove("tailscale")
      T.eq(p:installed("tailscale"), false)
      sb:fake("pm", "offline")
      local d, why = p:dry_run("cloudflared")
      -- opkg with package lists already fetched can't tell offline from not in the feed
      T.eq(d, nil); T.eq(why, pm == "apk" and "offline" or "no_pkg")
    end)
    sb:close()
    if not ok then error(err, 0) end
  end
  local d, why = PL.open({ sys = fake({}), P = OPENWRT }):dry_run("tailscale")
  T.eq(d, nil); T.eq(why, "no_pkg_manager")
end)

T.test("remote plans name the router's own install command (bug 2)", function()
  local TS, CF = require "jiospidown.remote.tailscale", require "jiospidown.remote.cloudflare"
  local install = { manager = "opkg", packages = { { name = "tailscale" } }, download_bytes = 1, installed_bytes = 3, estimated = true }
  local function tech(p) for _, a in ipairs(p.actions) do if a.id == "install" then return a.tech end end end
  T.match(tech(TS.plan({}, {}, { installed = false, install = install })), "^opkg install tailscale")
  T.eq(tech(CF.plan({}, {}, { installed = false, install = { manager = "opkg", download_bytes = 1, installed_bytes = 3 } })), "opkg install cloudflared")
  install.manager = "apk"
  T.match(tech(TS.plan({}, {}, { installed = false, install = install })), "^apk add tailscale")
end)
