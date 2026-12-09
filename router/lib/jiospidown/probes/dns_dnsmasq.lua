-- probes/dns_dnsmasq: the dnsmasq query log, written by dnsmasq with log-queries: the
-- `logfile` UCI gives it when the dns_setup probe (dnsmasq_uci) reports one, else <run>/dns.log
-- (a vendor module may keep the dnsmasq config pointing at that).
-- Probe interface (plan section 4):
--   dns_p:poll()        -> { events newer than the last call }; trims the log past 512 kB
--   dns_p:seed()        -> { every event in the log as it is now } (startup: learn names
--                          without counting); the next poll() starts after them
--   dns_p:status()      -> { logging, source = "dnsmasq", covers_all_clients, note }
--   dns_p:setup(on)     -> nil, "manual", true   (never restarts dnsmasq on its own; phase 5/7)
-- An event: { ts, kind, client, name, qtype, value, id, cached }
--   kind   query | answer | cname | blocked | failed | forwarded | other
--          answer/cname/failed come from "reply" and "cached" lines (cached = true for the
--          latter); "other" is any line that ends a CNAME chain without meaning anything else
--   name   lower-case for query/blocked; as logged for answers (dnsstate lower-cases)
-- Plain functions:
--   init(cfg, path); read(off) -> text, new offset, size; trim(); each_line(fn) -> end offset;
--   logging() -> is there a log; parse_line(line) -> event or nil
local sys = require "jiospidown.sys"

local M = { DOMAIN = "dns", SRC = "dnsmasq" }
local LOG
function M.init(cfg, path) LOG = path or (cfg.run_dir .. "/dns.log"); M.PATH = LOG end

function M.read(off)
  local f = sys.open(LOG, "r"); if not f then return nil end
  local size = f:seek("end")
  if size < off then off = 0 end
  f:seek("set", off)
  local data = f:read(262144) or ""
  off = f:seek(); f:close()
  return data, off, size
end

function M.trim() local w = sys.open(LOG, "w"); if w then w:close() end end

function M.each_line(fn)
  local f = sys.open(LOG, "r"); if not f then return nil end
  for line in f:lines() do fn(line) end
  local off = f:seek(); f:close()
  return off
end

function M.logging() return sys.open(LOG, "r") ~= nil end

-- both dnsmasq line formats: plain log-queries, and log-queries=extra ("<serial> <client>/<port> ...")
function M.parse_line(line)
  local qt, dom, ip = line:match("query%[(%w+)%] (%S+) from (%S+)")
  if qt then
    return { kind = "query", qtype = qt, name = dom:lower(), client = ip, id = tonumber(line:match(": (%d+) [%x%.:]+/%d+ query%[") or "") }
  end
  if line:find("query[", 1, true) then return { kind = "other" } end
  local bd = line:match("adblock%.hosts (%S+) is 0%.0%.0%.0")
  if bd then return { kind = "blocked", name = bd:lower(), value = "0.0.0.0" } end
  local k, d2, ans = line:match(" (%a+) (%S+) is (%S+)")
  if k == "reply" or k == "cached" then
    local kind = (ans == "SERVFAIL" or ans == "REFUSED") and "failed" or ans == "<CNAME>" and "cname" or "answer"
    return { kind = kind, name = d2, value = ans, cached = k == "cached" }
  end
  if line:find(" forwarded ", 1, true) then return { kind = "forwarded" } end
  return { kind = "other" }
end

------------------------------------------------------------------ probe interface
local P = {}
P.__index = P

-- usable with a query log, or when dnsmasq is installed (logging can be turned on: degraded)
-- the query log: where UCI tells dnsmasq to write it (dns_setup probe, dnsmasq_uci), else
-- <run>/dns.log (vendor firmware: a profile module keeps dnsmasq pointed there)
local function log_of(ctx)
  local ds = ctx.probes and ctx.probes.dns_setup
  if ds and ds.log_path then local ok, p = pcall(ds.log_path, ds); if ok and type(p) == "string" and p ~= "" then return p end end
  return (ctx.cfg.run_dir or "/tmp/jiospidown") .. "/dns.log"
end
M.log_of = log_of

function M.detect(ctx)
  local log = log_of(ctx)
  local f = sys.open(log, "r")
  if f then f:close(); return 10, "logging" end
  if sys.exists("/usr/sbin/dnsmasq") or sys.exists("/etc/init.d/dnsmasq") then return 5, "logging_off" end
  return 0, "no_dnsmasq"
end

function M.new(ctx) M.init(ctx.cfg, log_of(ctx)); return setmetatable({ cfg = ctx.cfg, off = 0 }, P) end

local function events(text, out, now)
  for line in text:gmatch("[^\n]+") do
    local e = M.parse_line(line)
    e.ts = now
    out[#out + 1] = e
  end
  return out
end

function P:poll()
  local data, off, size = M.read(self.off)
  if not data then return {} end
  self.off = off
  local out = events(data, {}, sys.time())
  if size > 524288 then M.trim(); self.off = 0 end   -- keep the log small; dnsmasq appends with O_APPEND
  return out
end

function P:seed()
  local out, now = {}, sys.time()
  local off = M.each_line(function(line) local e = M.parse_line(line); e.ts = now; out[#out + 1] = e end)
  if off then self.off = off end
  return out
end

function P:status()
  local on = M.logging()
  return { logging = on, source = "dnsmasq", covers_all_clients = nil, note = not on and "logging_off" or nil }
end

function P:setup() return nil, "manual", true end

return M
