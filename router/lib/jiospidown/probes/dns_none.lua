-- probes/dns_none: no DNS source on this router (no dnsmasq log, no AdGuard Home).
-- Chosen when nothing else scores, so the analytics always have a dns_p to call.
local M = { DOMAIN = "dns", SRC = "none" }
local P = {}
P.__index = P
function M.detect() return 1, "no_dns_source" end
function M.new(ctx) return setmetatable({ cfg = ctx.cfg }, P) end
function P:poll() return {} end
function P:seed() return {} end
function P:status() return { logging = false, source = nil, covers_all_clients = nil, note = "no_dns_source" } end
function P:setup() return nil, "no_dns_source" end
return M
