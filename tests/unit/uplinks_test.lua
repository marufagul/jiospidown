-- Uplinks & Modem unit tests (uplinks.lua):
-- USB power warnings parser, drop history ring cap, persistent MAC + IPv6 relay UCI builder.
local T = ...
local UL = require "jiospidown.uplinks"

T.test("uplinks: parse_usb_power_warn catches under-voltage and over-current", function()
  local dmesg = "[12.34] usb 1-1: over-current condition on port 1\n[14.55] hwmon: under-voltage detected!\n"
  local w = UL.parse_usb_power_warn(dmesg)
  T.eq(#w, 2)
  T.eq(w[1].kind, "overcurrent")
  T.eq(w[2].kind, "undervoltage")
end)

T.test("uplinks: record_drop caps ring and build_usb_pin_uci includes IPv6 relay", function()
  local drops = {}
  for i = 1, 50 do drops = UL.record_drop(drops, "wan", "flap_" .. i, 1000 + i) end
  T.eq(#drops, UL.MAX_DROPS)
  T.eq(drops[1].reason, "flap_50")

  local lines = UL.build_usb_pin_uci("usb0", "AA:BB:CC:DD:EE:01", true)
  T.eq(#lines, 4)
  T.eq(lines[1], "network.usb0.macaddr='aa:bb:cc:dd:ee:01'")
  T.eq(lines[2], "dhcp.usb0.ra='relay'")
end)
