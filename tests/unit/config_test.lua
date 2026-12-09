-- config.lua: the parsers, the LAN pattern, load order and profile detection on the fixtures.
local T = ...
local sys = require "jiospidown.sys"
local config = require "jiospidown.config"

T.test("settings.parse reads config/option/list with quotes and comments", function()
  local s = require("jiospidown.settings").parse([[
# a comment
config jiospidown 'main'
	option enabled '1'
	option data_dir '/srv/jiospidown'     # trailing comment
	option profile auto

config interface
	option name 'wan'
	option role "wan"
config wifi 'wifi'
	list ifname 'phy0-ap0'
	list ifname 'phy1-ap0'
]])
  T.eq(#s, 3)
  T.eq(s[1].type, "jiospidown"); T.eq(s[1].name, "main"); T.same(s[1].o, { enabled = "1", data_dir = "/srv/jiospidown", profile = "auto" })
  T.eq(s[2].type, "interface"); T.eq(s[2].name, nil); T.eq(s[2].key, "@interface[0]"); T.same(s[2].o, { name = "wan", role = "wan" })
  T.same(s[3].o.ifname, { "phy0-ap0", "phy1-ap0" })
end)

T.test("parse_uci_show reads named, anonymous and list values", function()
  local s = config.parse_uci_show([[
jiospidown.main=jiospidown
jiospidown.main.run_dir='/tmp/jiospidown'
jiospidown.@interface[0]=interface
jiospidown.@interface[0].name='wan'
jiospidown.@interface[0].kind='device'
jiospidown.wifi=wifi
jiospidown.wifi.ifname='phy0-ap0' 'phy1-ap0'
]])
  T.eq(#s, 3)
  T.same(s[1], { type = "jiospidown", name = "main", o = { run_dir = "/tmp/jiospidown" } })
  T.same(s[2], { type = "interface", o = { name = "wan", kind = "device" } })
  T.same(s[3].o.ifname, { "phy0-ap0", "phy1-ap0" })
end)

T.test("lan_pattern is octet-aligned", function()
  T.eq(config.lan_pattern("192.168.1.1", 24), "^192%.168%.1%.")
  T.eq(config.lan_pattern("10.0.0.1", 16), "^10%.0%.")
  T.eq(config.lan_pattern("10.0.0.1", 8), "^10%.")
  T.eq(config.lan_pattern("10.1.2.1", 23), "^10%.1%.2%.")
  T.eq(config.lan_pattern("nope"), nil)
  T.ok(("192.168.1.23"):match(config.lan_pattern("192.168.1.1", 24)))
  T.ok(not ("192.168.10.23"):match(config.lan_pattern("192.168.1.1", 24)))
end)

local function load_on(fixture, env, conf)
  local tmp = T.tmpdir()
  if conf then T.writef(tmp .. "/jiospidown.conf", conf) end
  local getenv = sys.getenv
  sys.getenv = function(k) if env and env[k] ~= nil then return env[k] end; if k:match("^JIOSPIDOWN_") then return nil end; return getenv(k) end
  sys.setup({ replay = T.fixture(fixture), own = { BASE = tmp } })
  local ok, cfg = pcall(config.load, { base = tmp })
  sys.getenv = getenv
  sys.setup({})
  os.execute("rm -rf " .. tmp)
  if not ok then error(cfg, 0) end
  return cfg, tmp
end

T.test("generic fixture: everything auto-detected from ubus", function()
  local c = load_on("generic-synthetic")
  -- the synthetic Jio-shaped router has /tmp/sysinfo: the Jio AX6000 profile (extends generic)
  T.eq(c.profile, "jiorouter-ax6000"); T.eq(c.src.profile, "auto")
  T.same(c.vendor, {}, "generic behaviour: no vendor modules")
  T.eq(c.wan, "pppoe-wan"); T.eq(c.src.wan, "auto")
  T.eq(c.lan, "br-lan"); T.eq(c.lan_ip, "192.168.1.1"); T.eq(c.lan_mask, 24)
  T.same(c.wifi, { "phy0-ap0", "phy1-ap0" })
  T.eq(c.home_cc, nil); T.eq(c.run_dir, "/tmp/jiospidown"); T.eq(c.tick_active, 2)
end)

T.test("load order: environment > jiospidown.conf > profile", function()
  local conf = "config jiospidown 'main'\n\toption run_dir '/run/x'\n\toption tick_idle '30'\nconfig interface\n\toption name 'eth9'\n\toption kind 'device'\n\toption role 'wan'\n"
  local c = load_on("generic-synthetic", { JIOSPIDOWN_PROFILE = "jiorouter-ax6000" }, conf)
  T.eq(c.wan, "eth9"); T.eq(c.src.wan, "file")
  T.eq(c.run_dir, "/run/x"); T.eq(c.tick_idle, 30)
  T.eq(c.src.profile, "env")
  c = load_on("generic-synthetic", { JIOSPIDOWN_WAN = "eth7", JIOSPIDOWN_RUN = "/run/y" }, conf)
  T.eq(c.wan, "eth7"); T.eq(c.src.wan, "env"); T.eq(c.run_dir, "/run/y")
end)

T.test("an unknown pinned profile falls back to generic", function()
  local c = load_on("generic-synthetic", { JIOSPIDOWN_PROFILE = "no-such-router" })
  T.eq(c.profile, "generic"); T.eq(c.src.profile, "fallback")
end)

T.test("per_device_domains: off by default, a features switch", function()
  T.eq(load_on("generic-synthetic").per_device_domains, false)
  T.eq(load_on("generic-synthetic", nil, "config features 'features'\n\toption per_device_domains '1'\n").per_device_domains, true)
  T.eq(load_on("generic-synthetic", nil, "config features 'features'\n\toption per_device_domains '0'\n").per_device_domains, false)
end)

T.test("Jio-shaped stock 25.12 router: topology from netifd + firewall zones", function()
  local c = load_on("generic/jio-pppoe")
  T.eq(c.profile, "generic")
  T.eq(c.wan, "pppoe-wan"); T.eq(c.src.wan, "auto"); T.eq(c.wans, nil, "one WAN")
  T.eq(c.lan, "br-lan"); T.eq(c.lan_ip, "192.168.1.1"); T.eq(c.lan_mask, 24)
  T.same(c.wifi, { "phy0-ap0", "phy1-ap0", "phy1-ap1" })
  T.eq(c.topology, "router"); T.eq(c.src.topology, "auto"); T.eq(c.uplink, nil)
end)

T.test("Jio-shaped router as an access point: no WAN, uplink is the LAN bridge", function()
  local c = load_on("generic/jio-ap")
  T.eq(c.topology, "ap")
  T.eq(c.wan, nil); T.eq(c.uplink, "br-lan")
  T.eq(c.lan, "br-lan"); T.eq(c.lan_ip, "192.168.1.2")
end)

T.test("real netifd (25.12 lab): two WANs ranked by metric", function()
  local c = load_on("generic/container-25.12.6")
  T.eq(c.wan, "wan"); T.same(c.wans, { "wan", "eth1.100" }); T.eq(c.topology, "router"); T.eq(c.lan, "br-lan")
end)

T.test("features: set_feature writes one option, read_features reads it back (`config features` wins over the old spelling)", function()
  local tmp = T.tmpdir()
  T.writef(tmp .. "/jiospidown.conf", "config jiospidown 'main'\n\toption per_device_domains '1'\n\nconfig features\n\toption per_device_domains '1'\n")
  T.eq((config.set_feature(tmp, "per_device_domains", false)), true)
  T.eq(T.readf(tmp .. "/jiospidown.conf"), "config jiospidown 'main'\n\toption per_device_domains '1'\n\nconfig features\n\toption per_device_domains '0'\n",
       "the unnamed `config features` is edited in place")
  T.writef(tmp .. "/jiospidown.conf", "config features 'features'\n\toption per_device_domains '0'\nconfig jiospidown 'main'\n\toption per_device_domains '1'\n")
  T.eq(config.read_features(tmp).per_device_domains, false, "`config features` wins over the jiospidown section")
  T.writef(tmp .. "/jiospidown.conf", "config jiospidown 'main'\n\toption per_device_domains 'on'\n")
  T.eq(config.read_features(tmp).per_device_domains, true)
  T.writef(tmp .. "/jiospidown.conf", "config jiospidown 'main'\n")
  T.eq(config.read_features(tmp).per_device_domains, nil)
  local ok, how = config.set_feature(tmp, "per_device_domains", true)
  T.eq(ok, true); T.eq(how, "file"); T.eq(config.read_features(tmp).per_device_domains, true)
  T.eq((config.set_feature(tmp, "per_device_domains", "1")), nil, "only booleans")
  T.eq((config.set_feature(tmp, "nope", true)), nil, "only known switches")
  os.execute("rm -rf " .. tmp)
end)
