-- probes/dns_extras: detects dnsmasq-full flags, AdGuard, Unbound, SmartDNS, Stubby, https-dns-proxy & banIP.
local sys = require "jiospidown.sys"
local M = {}

function M.probe()
  local dm_bin = sys.has_bin and sys.has_bin("dnsmasq") or false
  local dm_ver = dm_bin and (sys.run_for and sys.run_for("dnsmasq --version 2>/dev/null", 1) or "") or ""
  local dm_full = dm_ver:find("nftset", 1, true) ~= nil or dm_ver:find("DNSSEC", 1, true) ~= nil
  local ag = (sys.exists and sys.exists("/etc/AdGuardHome.yaml")) or false
  local unbound = sys.has_bin and sys.has_bin("unbound") or false
  local smartdns = sys.has_bin and sys.has_bin("smartdns") or false
  local stubby = sys.has_bin and sys.has_bin("stubby") or false
  local hdp = sys.has_bin and sys.has_bin("https-dns-proxy") or false
  local banip = sys.exists and sys.exists("/etc/init.d/banip") or false
  local resolvers = {}
  if ag then resolvers[#resolvers + 1] = "adguard" end
  if dm_bin then resolvers[#resolvers + 1] = "dnsmasq" end
  if unbound then resolvers[#resolvers + 1] = "unbound" end
  if smartdns then resolvers[#resolvers + 1] = "smartdns" end
  return {
    status = #resolvers > 0 and "native" or "missing",
    src = ag and "adguard" or (dm_bin and "dnsmasq" or nil),
    provider = "dns_extras",
    why = #resolvers == 0 and "no_dns_server" or nil,
    signals = { { key = "resolver", source = "path", weight = 1.0, present = #resolvers > 0 } },
    subcaps = {
      active_resolvers = resolvers,
      dnsmasq_full = dm_full,
      dnssec = dm_ver:find("DNSSEC", 1, true) ~= nil,
      nftset = dm_ver:find("nftset", 1, true) ~= nil,
      dot_stubby = stubby,
      doh_proxy = hdp,
      banip = banip,
    },
  }
end

return M
