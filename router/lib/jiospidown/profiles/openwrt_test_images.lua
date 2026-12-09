-- The OpenWrt root file systems the test suite runs in (armsr-armv8, in Docker: dev/test.sh,
-- dev/smoke-packages.sh). Registry only: an empty match list, so it is listed in docs/hardware.md
-- but never picked for a real router.
return {
  id = "openwrt-test-images",
  name = "OpenWrt test images (armsr-armv8, Docker)",
  vendor_name = "OpenWrt", soc = "ARMv8 (emulated)",
  match = {},
  firmware = { openwrt = ">=24.10" },
  extends = "generic",
  install = { "apk", "ipk", "tarball" },
  tested = {
    { firmware = "OpenWrt 25.12.6", jiospidown = "0.9.0", date = "2026-12", by = "CI", status = "works" },
    { firmware = "OpenWrt 24.10.4", jiospidown = "0.9.0", date = "2026-12", by = "CI", status = "works" },
  },
  features = { wifi = "none", wired = "ok", flow_bytes = "ok", crash = "none", usb = "none" },
  status = "CI",
  notes = "Every commit: unit tests, replay of the recorded fixtures, package build and install with procd (no radios).",
}
