-- JioRouter Qualcomm IPQ family (Qualcomm JIDU6101 / AX3000 / AX5400) — distinct from the Filogic MT7986A
-- variant so target-qualified rules match Qualcomm hardware first and avoid Filogic profile collision.
return {
  id = "jiorouter-ipq",
  name = "JioRouter IPQ (Qualcomm JIDU6101 / AX3000 / AX5400)",
  vendor_name = "JioRouter",
  soc = "Qualcomm IPQ",
  match = {
    { target = "^qualcommax", board_name = "jio,jidu6101" },
    { target = "^qualcommax", board_name = "jiorouter,ax6000-jidu6101" },
    { target = "^ipq", board_name = "jio,jidu6101" },
    { board_name = "jio,jidu6101-ipq" },
    { board_name = "jiorouter,jidu6101-ipq" },
    { target = "^qualcommax", model = "^Jio" },
    { target = "^ipq", model = "^Jio" },
  },
  family = { target = "qualcommax/ipq50xx" },
  firmware = { openwrt = ">=24.10" },
  extends = "generic",
  board = { model = "JioRouter IPQ", soc = "", fw = "OpenWrt" },
  install = { "apk", "ipk", "tarball" },
  tested = {},
  features = { wifi = "ok", wired = "ok", flow_bytes = "auto", crash = "ok", usb = "ok" },
  status = "community",
  notes = "Qualcomm IPQ SoC variants (distinct from Filogic MT7986A). Uses target-qualified match rules so MediaTek and Qualcomm JIDU6101 hardware never collide; supports ECM/NSS/SFE offload detection, ath11k/hostapd radios, and USB storage.",
}
