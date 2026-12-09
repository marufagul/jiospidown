-- Profile for any OpenWrt router: no pins, no vendor modules; interfaces, Wi-Fi and the rest
-- are auto-detected by config.lua (plan section 6.3) and the probes are chosen by caps.select.
-- It is also the base that registry-only profiles extend (`extends = "generic"`).
return {
  id = "generic",
  name = "Any other OpenWrt router",
  match = function() return true end,
  defaults = {},          -- nothing: config.lua's built-in defaults and auto-detection apply
  probes = {},            -- unpinned domains auto-detect
  board = { model = "OpenWrt router", soc = "", fw = "OpenWrt" },
  quirks = { hostname_ignore = {}, klog_keep = { "anic", "Oops" }, klog_drop = {} },
  vendor = {},
  -- registry metadata (plan 16.11): what to expect from generic mode
  firmware = { openwrt = ">=24.10" },
  install = { "apk", "ipk" },
  features = { wifi = "auto", wired = "auto", flow_bytes = "auto", crash = "auto", usb = "auto" },
  status = "generic mode",
  notes = "Everything is detected on the router itself; `jiospidown doctor` shows what works. "
       .. "Send a router report to get your model listed.",
}
