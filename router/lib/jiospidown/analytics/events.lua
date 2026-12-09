-- analytics/events: the event list (P.events, newest 400) that the Events page shows; every
-- event is also queued for the cloud sync.
-- Public: init(L); event(mac, kind, text)
local sys = require "jiospidown.sys"
local U = require "jiospidown.util"
local Q = require "jiospidown.sync.queue"
local ring, now = U.ring, sys.now

local M = {}
local P
function M.init(L) P = L.P end

local function event(mac, kind, text)
  ring(P.events, { math.floor(now()), mac, kind, text }, 400)
  Q.uprow("events", math.floor(now()), mac, kind, text)
end
M.event = event

return M
