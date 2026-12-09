-- probes/dns_adguard: DNS lookups from AdGuard Home's query log (HTTP API, probes/adguard.lua).
-- For routers where clients query AdGuard Home directly on port 53 (owner's Jio, plan 8.5 and
-- 18.1 #4): the client of every lookup is exact and no dnsmasq restart is ever needed.
-- Probe interface (plan section 4):
--   dns_p:poll()    -> { events newer than the last call }   (GET /control/querylog, newest
--                      first, paged with older_than until the last entry seen; at most PAGES)
--   dns_p:seed()    -> { the newest page as events }; the next poll() starts after it
--   dns_p:status()  -> { logging, source = "adguard", covers_all_clients, note }
--   dns_p:setup(on) -> nil, "managed_in_adguard"     (turn the query log on in AdGuard Home)
-- Events are those of probes/adguard.lua events(): query, blocked, failed, forwarded, answer.
--
-- detect():
--   90 AdGuard answers, is running, its query log is on and it serves DNS on port 53
--    8 query log on, but AdGuard is not on port 53 (behind dnsmasq: it sees one client, the
--      router; a dnsmasq log, score 10, wins when there is one)
--    3 AdGuard answers but its query log is off ("querylog_off")
--    2 AdGuard answers 401/403: no or wrong password ("adguard_auth")
--    0 nothing answers at the configured URL ("no_adguard")
local sys = require "jiospidown.sys"
local A = require "jiospidown.probes.adguard"

local M = { DOMAIN = "dns", SRC = "adguard", PAGE = 50, PAGES = 10 }
local P = {}
P.__index = P

function M.detect(ctx)
  local cfg = ctx.cfg or {}
  local st, why = A.status(cfg)
  if not st then return why == "auth" and 2 or 0, why == "auth" and "adguard_auth" or "no_adguard" end
  local ql = A.querylog_config(cfg)
  if ql and ql.enabled == false then return 3, "querylog_off" end
  if st.running == false then return 3, "adguard_not_running" end
  if tonumber(st.dns_port) ~= 53 then return 8, "adguard_not_on_53" end
  return 90, "adguard"
end

function M.new(ctx) return setmetatable({ cfg = ctx.cfg or {}, last = nil, clients = {} }, P) end

-- the router's own addresses: lookups from these mean AdGuard sits behind another resolver
local function own_addr(cfg, ip)
  return ip == "127.0.0.1" or ip == "::1" or ip == "localhost" or (cfg.lan_ip ~= nil and ip == cfg.lan_ip)
end

-- entries newer than self.last, oldest first (pages back with older_than when a page is all new)
local function fetch(self, pages)
  local out, older = {}, nil
  for _ = 1, pages do
    local path = "/control/querylog?limit=" .. M.PAGE .. (older and ("&older_than=" .. older) or "")
    local r = A.get(self.cfg, path)
    if not r or type(r.data) ~= "table" then break end
    local stop = false
    for _, e in ipairs(r.data) do
      local t = A.parse_time(e.time)
      if t and self.last and t <= self.last then stop = true; break end
      out[#out + 1] = { e = e, t = t }
    end
    if stop or #r.data < M.PAGE or not self.last then break end
    older = r.oldest or (r.data[#r.data] and r.data[#r.data].time)
    if not older then break end
    older = older:gsub("%+", "%%2B"):gsub(":", "%%3A")
  end
  local evs = {}
  for i = #out, 1, -1 do
    local x = out[i]
    if x.t and (not self.last or x.t > self.last) then self.last = x.t end
    if x.e.client then self.clients[x.e.client] = true end
    for _, ev in ipairs(A.events(x.e, x.t and math.floor(x.t) or sys.time())) do evs[#evs + 1] = ev end
  end
  return evs
end

function P:poll() return fetch(self, self.last and M.PAGES or 1) end
function P:seed() return fetch(self, 1) end

function P:status()
  local st, why = A.status(self.cfg)
  if not st then return { logging = false, source = "adguard", note = why == "auth" and "adguard_auth" or "adguard_unreachable" } end
  local ql = A.querylog_config(self.cfg) or {}
  local note, all
  if ql.enabled == false then note = "querylog_off"
  elseif ql.anonymize_client_ip then note = "clients_anonymized"; all = false
  elseif tonumber(st.dns_port) ~= 53 then note = "adguard_not_on_53"; all = false end
  -- every client so far is the router itself: dnsmasq (or another resolver) forwards to AdGuard
  local n, mine = 0, 0
  for ip in pairs(self.clients) do n = n + 1; if own_addr(self.cfg, ip) then mine = mine + 1 end end
  if n > 0 and n == mine then all = false; note = note or "only_router_queries" elseif n > 0 and all == nil then all = true end
  return { logging = ql.enabled ~= false, source = "adguard", covers_all_clients = all, note = note }
end

function P:setup() return nil, "managed_in_adguard" end

return M
