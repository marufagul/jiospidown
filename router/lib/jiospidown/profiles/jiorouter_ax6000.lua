-- JioRouter AX6000 family (JIDU6101, JIDU6J01, JIDU6401) — MediaTek Filogic MT7986A on OpenWrt.
-- Extends generic detection with Jio WAN VLAN/IPv6-PD/464XLAT awareness, MediaTek WED hardware
-- offload reporting, encrypted DNS-over-TLS (stubby), USB NAS/Media, and Jio homelab services.
return {
  id = "jiorouter-ax6000",
  name = "JioRouter AX6000 (JIDU6101 / JIDU6J01 / JIDU6401)",
  vendor_name = "JioRouter",
  soc = "MediaTek MT7986A",
  match = {
    { board_name = "jiorouter,ax6000-jidu6j01" },
    { board_name = "jiorouter,ax6000-jidu6101" },
    { board_name = "jio,jidu6101" },
    { board_name = "jiorouter,ax6000-jidu6401" },
    { board_name = "jio,jidu6401" },
    { model = "^JioRouter AX6000" },
  },
  family = { target = "mediatek/filogic" },
  firmware = { openwrt = ">=25.12" },
  extends = "generic",
  board = { model = "JioRouter AX6000", soc = "MediaTek MT7986A", fw = "OpenWrt" },
  install = { "apk" },
  tested = {
    { firmware = "OpenWrt 25.12", jiospidown = "1.0.0", date = "2026-12", by = "marufagul", status = "works" },
  },
  features = { wifi = "ok", wired = "ok", flow_bytes = "to-measure", crash = "ok", usb = "ok" },
  status = "works",
  notes = "MediaTek Filogic MT7986A AX6000. Supports Jio VLAN WAN, DHCPv6-PD + 464XLAT, WED flow offload (pair with nlbwmon for per-host totals), Stubby DoT, USB Samba/MiniDLNA storage, and optional homelab daemons.",
}
