-- Optional MT7976-SDR / ICAP RF Spectrum Lab probe tests.
local T = ...
local SP = require "jiospidown.spectrum"

T.test("spectrum: /proc/net/tcp listens on port 8074 (0x1F8A)", function()
  local tcp = "  sl  local_address rem_address   st\n   0: 00000000:1F8A 00000000:0000 0A 00000000:00000000\n"
  local closed = "  sl  local_address rem_address   st\n   0: 00000000:1F8A 00000000:0000 01 00000000:00000000\n"
  T.eq(SP.port_listening(tcp, ""), true)
  T.eq(SP.port_listening(closed, ""), false)
  T.eq(SP.port_listening("", ""), false)
end)

T.test("spectrum: board compatibility and state evaluation", function()
  local s1 = SP.evaluate({ model = "JioRouter AX6000 (JIDU6401)", target = "mediatek/filogic", arch = "aarch64_cortex-a53", kernel = "6.12.94" })
  T.eq(s1.state, "needs_module")
  T.eq(s1.supported, true)
  T.eq(s1.kernel_match, false)
  T.eq(s1.bundled, false)
  T.eq(s1.kills_wifi, true)

  local s2 = SP.evaluate({ model = "JIDU6801", target = "mediatek/filogic", arch = "aarch64" })
  T.eq(s2.state, "unsupported")
  T.eq(s2.compat_reason, "secure_boot")

  local s3 = SP.evaluate({ model = "JIDU6J11", target = "qualcommax/ipq95xx", arch = "aarch64" })
  T.eq(s3.state, "unsupported")
  T.eq(s3.compat_reason, "wrong_soc")

  local s4 = SP.evaluate({ model = "JIDU6401", kernel = "6.18.64", icap_paths = { "/sys/kernel/debug/ieee80211/phy0/mt76/icap_shot" } })
  T.eq(s4.state, "needs_binary")
  T.eq(s4.kernel_match, true)

  local s5 = SP.evaluate({ model = "JIDU6401", kernel = "6.18.64", icap_paths = { "/sys/kernel/debug/ieee80211/phy0/mt76/icap_shot" }, bin_path = "/root/spectrum/spectrumd" })
  T.eq(s5.state, "ready")

  local s6 = SP.evaluate({ model = "JIDU6401", listening = true })
  T.eq(s6.state, "running")
  T.eq(s6.running, true)
end)
