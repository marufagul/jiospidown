-- Step 6 unit tests: Scheduled Parental Controls (octal-safe HH:MM, overnight windows, nft rules),
-- MTU binary probe, mwan3/odhcpd coexistence audits, Channel AI AP_SCAN/CSA/country=IN/call_guard.
local T = ...
local RT = require "jiospidown.routertools"
local W = require "jiospidown.wifienv"
local IW = require "jiospidown.probes.wifienv_iw"

T.test("routertools: hhmm_min handles leading zero 08/09 without BusyBox octal trap", function()
  T.eq(RT.hhmm_min("08:09"), 8 * 60 + 9)
  T.eq(RT.hhmm_min("09:08"), 9 * 60 + 8)
  T.eq(RT.hhmm_min("25:00"), nil)
  local overnight = { mac = "02:00:5e:00:00:01", start = "22:00", stop = "06:30", enabled = true }
  T.eq(RT.rule_active_at(overnight, 23 * 60, 1), true)
  T.eq(RT.rule_active_at(overnight, 5 * 60, 2), true)
  T.eq(RT.rule_active_at(overnight, 12 * 60, 2), false)
end)

T.test("routertools: pc_nft, binary_mtu and coexistence audits", function()
  local nft = RT.pc_nft({ "02:00:5E:00:00:0A" })
  T.match(nft, "table inet jiospidown_pc")
  T.match(nft, "elements = { 02:00:5e:00:00:0a }")
  local mtu = RT.binary_mtu("1.1.1.1", "wan", 576, 1500, function(sz) return sz <= 1464 end)
  T.eq(mtu.mtu, 1492); T.eq(mtu.mss, 1452)
  T.eq(RT.audit_mwan3("mwan3.globals.mmx_mask='0x3F00'\n").tailscale_conflict, true)
  T.eq(RT.audit_mwan3("mwan3.globals.mmx_mask='0x0F00'\n").tailscale_conflict, false)
  T.eq(RT.audit_dhcp_master("dhcp.wan6.master='1'\ndhcp.wanb6.master='1'\n").ok, false)
  T.eq(RT.audit_dhcp_master("dhcp.wan6.master='1'\n").ok, true)
end)

T.test("wifienv / channel AI: AP_SCAN capability, CSA payload, survey TX, country=IN and voice guard", function()
  T.eq(IW.has_ap_scan("Supported interface modes:\n\t * AP\nDevice supports AP mode scan.\n"), true)
  T.eq(IW.has_ap_scan("Supported interface modes:\n\t * AP\n"), false)
  T.same(IW.csa_args("5", 149), { freq = 5745, bcn_count = 10, count = 10 })
  T.eq(IW.survey_tx_ms("frequency:\t5745 MHz [in use]\nchannel active time:\t1000 ms\nchannel transmit time:\t42 ms\n", 5745), 42)
  local H = W.handlers({ voip_active = true, cfg = { run_dir = "/tmp" } })
  T.same({ H.chan_set({ band = "5", ch = 36, width = 80 }) }, { nil, "active_call" })
  local docIN = { country = "IN", radios = { { id = "w0", band = "5", allowed = { { ch = 169 } } } } }
  T.same({ W.plan(docIN, { band = "5", ch = 169, width = 20 }, 1000, nil) }, { nil, "channel" })
end)
