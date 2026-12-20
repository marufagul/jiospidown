-- Dynamic DNS manager unit tests (ddns.lua):
-- active provider allowlist (blocks retired services), CGNAT / double-NAT IPv4 gating while keeping IPv6.
local T = ...
local DD = require "jiospidown.ddns"

T.test("ddns: rejects retired providers and accepts modern active ones", function()
  local p, why = DD.KINDS.ddns_provider("dnsomatic")
  T.eq(p, nil)
  T.eq(why, "retired_provider")
  local p2, why2 = DD.KINDS.ddns_provider("duiadns")
  T.eq(p2, nil)
  T.eq(why2, "retired_provider")
  T.eq(DD.KINDS.ddns_provider("cloudflare"), "cloudflare")
  T.eq(DD.KINDS.ddns_provider("duckdns"), "duckdns")
  T.eq(DD.KINDS.ddns_provider("porkbun"), "porkbun")
  T.eq(DD.KINDS.ddns_provider("freemyip"), "freemyip")
end)

T.test("ddns: gate_record pauses IPv4 behind CGNAT/double-NAT while keeping IPv6", function()
  local g1 = DD.gate_record({ id = "h1", ipv4 = true, ipv6 = true }, { status = "cgnat" })
  T.eq(g1.ipv4_effective, false)
  T.eq(g1.ipv6_effective, true)
  T.eq(g1.ipv4_blocked_reason, "cgnat")

  local g2 = DD.gate_record({ id = "h1", ipv4 = true, ipv6 = true }, { status = "public" })
  T.eq(g2.ipv4_effective, true)
  T.eq(g2.ipv6_effective, true)
  T.eq(g2.ipv4_blocked_reason, nil)
end)
