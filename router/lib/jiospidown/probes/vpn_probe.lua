-- probes/vpn_probe: lightweight discovery for WireGuard, AmneziaWG, OpenVPN, Tailscale, ZeroTier & mwan3.
local sys = require "jiospidown.sys"
local M = {}

function M.probe()
  local wg = sys.has_bin and sys.has_bin("wg") or false
  local awg = sys.has_bin and sys.has_bin("awg") or false
  local ovpn = sys.has_bin and sys.has_bin("openvpn") or false
  local ts = sys.has_bin and sys.has_bin("tailscale") or false
  local zt = sys.has_bin and sys.has_bin("zerotier-cli") or false
  local mwan3 = sys.exists and sys.exists("/etc/config/mwan3") or false
  local any = wg or awg or ovpn or ts or zt
  if not any then
    return {
      status = "missing", confidence = 0, why = "no_vpn_tools",
      subcaps = { wireguard = false, amneziawg = false, openvpn = false, tailscale = false, zerotier = false, mwan3 = mwan3 },
      signals = {},
    }
  end
  return {
    status = "native", src = "path", provider = "vpn_probe",
    signals = { { key = "vpn_bin", source = "path", weight = 1.0, present = true } },
    subcaps = {
      wireguard = wg, amneziawg = awg, openvpn = ovpn,
      tailscale = ts, zerotier = zt, mwan3 = mwan3,
    },
  }
end

return M
