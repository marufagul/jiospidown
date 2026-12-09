-- jio/init: aggregates optional Jio / OpenWrt modular inspectors (WAN VLAN/464XLAT/WED,
-- generic DoT stubby, USB NAS/Media, and active homelab services) with a 10 s cache so the
-- 2 s collector loop adds negligible overhead.
local sys = require "jiospidown.sys"
local WAN = require "jiospidown.jio.wan"
local DOT = require "jiospidown.jio.dot"
local STG = require "jiospidown.jio.storage"
local HL  = require "jiospidown.jio.homelab"

local M = { CACHE_TTL = 10 }
local cache = { at = -1, doc = nil }

function M.read(ctx)
  local t = sys.now()
  if cache.doc and (t - cache.at) < M.CACHE_TTL and not sys.replay then return cache.doc end
  local d = {}
  local okw, w = pcall(WAN.read, ctx); if okw and w then d.wan = w end
  local okd, dt = pcall(DOT.read, ctx); if okd and dt then d.dot = dt end
  local oks, st = pcall(STG.read, ctx); if oks and st then d.storage = st end
  local okh, hl = pcall(HL.read, ctx); if okh and hl then d.homelab = hl end
  if next(d) == nil then d = nil end
  cache.at, cache.doc = t, d
  return d
end

function M.reset() cache = { at = -1, doc = nil } end

return M
