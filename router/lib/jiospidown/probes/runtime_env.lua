-- probes/runtime_env: detects Lua/ucode versions, BusyBox applets, CA bundle, arch & kernel.
local sys = require "jiospidown.sys"
local M = {}

local APPLETS = { "iw", "iwinfo", "ubus", "uci", "nft", "iptables", "bridge", "brctl", "swconfig", "devlink", "ethtool", "tcpdump", "conntrack", "nlbwmon", "smartctl", "lldpcli", "sort", "head", "tail", "timeout", "du", "uclient-fetch", "curl", "wget" }

function M.probe()
  local applets = {}
  for _, a in ipairs(APPLETS) do
    applets[a] = sys.has_bin and sys.has_bin(a) or false
  end
  local kver = (sys.readf("/proc/sys/kernel/osrelease") or ""):gsub("%s+$", "")
  local arch = sys.run_for and (sys.run_for("uname -m 2>/dev/null", 1) or ""):gsub("%s+$", "") or ""
  local ca = (sys.exists and (sys.exists("/etc/ssl/certs/ca-certificates.crt") or sys.exists("/etc/ssl/cert.pem"))) or false
  local ucode = sys.has_bin and sys.has_bin("ucode") or false
  local now = sys.time and sys.time() or 0
  return {
    status = "native",
    src = "procfs+path",
    provider = "runtime_env",
    signals = {
      { key = "lua_ok", source = "vm", weight = 0.5, present = _VERSION ~= nil, hard_req = true },
      { key = "kernel_ver", source = "procfs", weight = 0.5, present = kver ~= "" },
    },
    subcaps = {
      lua_ver = _VERSION,
      ucode = ucode,
      applets = applets,
      ca_certs = ca,
      clock_synced = now > 1700000000,
      arch = arch ~= "" and arch or nil,
      kernel_ver = kver ~= "" and kver or nil,
    },
  }
end

return M
