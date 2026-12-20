-- jio/dot: Generic Encrypted DNS-over-TLS (stubby) inspector and preset switcher.
-- Strictly generic public DoT presets only (Cloudflare, Quad9, AdGuard Public).
-- Never writes any proprietary hostname or external account details.
local sys = require "jiospidown.sys"
local U = require "jiospidown.probes.putil"

local M = {}

M.PRESETS = {
  cloudflare = {
    label = "Cloudflare",
    resolvers = {
      { address = "1.1.1.1", tls_auth_name = "cloudflare-dns.com" },
      { address = "1.0.0.1", tls_auth_name = "cloudflare-dns.com" },
    },
  },
  quad9 = {
    label = "Quad9",
    resolvers = {
      { address = "9.9.9.9", tls_auth_name = "dns.quad9.net" },
      { address = "149.112.112.112", tls_auth_name = "dns.quad9.net" },
    },
  },
  adguard = {
    label = "AdGuard Public",
    resolvers = {
      { address = "94.140.14.14", tls_auth_name = "dns.adguard-dns.com" },
      { address = "94.140.15.15", tls_auth_name = "dns.adguard-dns.com" },
    },
  },
  quad9_unfiltered = {
    label = "Quad9 Unfiltered",
    resolvers = {
      { address = "9.9.9.10", tls_auth_name = "dns10.quad9.net" },
      { address = "149.112.112.10", tls_auth_name = "dns10.quad9.net" },
    },
  },
}

-- Retired / closed public DoT resolvers flagged during hygiene audit
M.RETIRED = {
  ["dns.mullvad.net"] = "Mullvad public DNS retired; switch to Cloudflare, Quad9, or AdGuard.",
  ["194.242.2.2"] = "Legacy public resolver endpoint retired.",
  ["194.242.2.3"] = "Legacy public resolver endpoint retired.",
}

function M.audit_retired(resolvers)
  local warns = {}
  for _, r in ipairs(resolvers or {}) do
    local a = tostring(r.address or "")
    local h = tostring(r.tls_auth_name or ""):lower()
    if M.RETIRED[h] then warns[#warns + 1] = { target = h, reason = M.RETIRED[h] }
    elseif M.RETIRED[a] then warns[#warns + 1] = { target = a, reason = M.RETIRED[a] } end
  end
  return warns
end

M.KINDS = {
  dot_preset = function(v)
    v = type(v) == "string" and v:lower() or ""
    if M.PRESETS[v] then return v end
    return nil, "dot_preset"
  end,
}

M.COMMANDS = {
  dot_preset = { args = { preset = "dot_preset" } },
}

local function classify(res)
  if #res == 0 then return nil, "none" end
  local first = res[1]
  local a, h = tostring(first.address or ""), tostring(first.tls_auth_name or ""):lower()
  if a == "1.1.1.1" or a == "1.0.0.1" or h == "cloudflare-dns.com" then return "Cloudflare", "cloudflare" end
  if a == "9.9.9.9" or a == "149.112.112.112" or h == "dns.quad9.net" then return "Quad9", "quad9" end
  if a == "9.9.9.10" or a == "149.112.112.10" or h == "dns10.quad9.net" then return "Quad9 Unfiltered", "quad9_unfiltered" end
  if a == "94.140.14.14" or a == "94.140.15.15" or h == "dns.adguard-dns.com" then return "AdGuard Public", "adguard" end
  return "Custom DoT", "custom"
end

function M.parse(uci_stubby, uci_dhcp, pid_out, has_init)
  local st_secs = U.uci(uci_stubby or "")
  local dh_secs = U.uci(uci_dhcp or "")
  local installed = (#st_secs > 0) or (has_init == true)
  if not installed then return nil end

  local g = U.find(st_secs, "global")
  local listen = g and U.list(g.o.listen_address) or {}
  local res = {}
  for _, s in ipairs(U.all(st_secs, "resolver")) do
    if s.o.address then
      res[#res + 1] = { address = s.o.address, tls_auth_name = s.o.tls_auth_name }
    end
  end
  local dm = U.find(dh_secs, "dnsmasq")
  local servers = dm and U.list(dm.o.server) or {}
  local wired_to_stubby = false
  for _, srv in ipairs(servers) do
    if tostring(srv):find("5453", 1, true) then wired_to_stubby = true; break end
  end
  local provider, preset = classify(res)
  local running = type(pid_out) == "string" and pid_out:match("%d+") ~= nil
  return {
    installed = true,
    running = running,
    transport = g and g.o.dns_transport or "GETDNS_TRANSPORT_TLS",
    listen = listen[1],
    provider = provider,
    preset = preset,
    upstream_count = #res,
    auth_host = res[1] and res[1].tls_auth_name or nil,
    dnsmasq_forwarded = wired_to_stubby,
    retired_warnings = M.audit_retired(res),
  }
end

function M.read()
  local uci_s = sys.uci_show("stubby")
  local has_init = sys.exists("/etc/init.d/stubby")
  if (not uci_s or uci_s == "") and not has_init then return nil end
  local uci_d = sys.uci_show("dhcp")
  local pid = sys.sh("pidof stubby")
  return M.parse(uci_s, uci_d, pid, has_init)
end

function M.handlers()
  return {
    dot_preset = function(args)
      local p = M.PRESETS[args.preset]
      if not p then return nil, "unknown preset" end
      if not sys.exists("/etc/config/stubby") and sys.uci_show("stubby") == "" then
        return nil, "stubby is not installed"
      end
      -- remove existing resolver sections cleanly (up to 8 max) before adding the 2 generic ones
      for _ = 1, 8 do
        local _, rc = sys.exec("uci -q delete stubby.@resolver[0]")
        if rc ~= 0 then break end
      end
      for _, r in ipairs(p.resolvers) do
        sys.exec("uci add stubby resolver >/dev/null")
        sys.exec("uci set stubby.@resolver[-1].address='" .. r.address .. "'")
        sys.exec("uci set stubby.@resolver[-1].tls_auth_name='" .. r.tls_auth_name .. "'")
      end
      sys.exec("uci commit stubby")
      if sys.exists("/etc/init.d/stubby") then sys.exec("/etc/init.d/stubby restart") end
      return { ok = true, preset = args.preset, provider = p.label }
    end,
  }
end

return M
