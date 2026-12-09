-- analytics/cast: AirPlay / Cast guess. A receiver found over mDNS pulls a steady stream from
-- the Wi-Fi while another Wi-Fi device sends about the same amount, and that traffic isn't
-- leaving for the internet. Needs two matching cycles in a row; the label holds for 20 s
-- after the last match.
-- Public: guess(devs, t, live)  sets devs[i].using.cast / .castto; state in live.cast
local MD = require "jiospidown.analytics.mdns"

local M = {}
function M.guess(devs, t, live)
  local mdns = MD.state
  live.cast = live.cast or {}
  local bymac = {}
  for _, d in ipairs(devs) do bymac[d.mac] = d end
  for _, r in ipairs(devs) do
    local m = r.ip and mdns.byip[r.ip]
    local c = live.cast[r.mac]
    if m and (m.s.airplay or m.s.cast) and r.down > 1.5e6 then
      local best
      for _, x in ipairs(devs) do
        if x ~= r and x.up > 1e6 and x.up > r.down * 0.6 and x.up < r.down * 1.6 and (live.wanup or 0) < x.up * 0.5
           and (not best or math.abs(x.up - r.down) < math.abs(best.up - r.down)) then best = x end
      end
      if best then
        if c and c.from == best.mac then c.n = c.n + 1; c.t = t
        else c = { from = best.mac, n = 1, t = t, kind = m.s.airplay and "AirPlay" or "Cast" }; live.cast[r.mac] = c end
      end
    end
    if c and t - c.t > 20 then live.cast[r.mac] = nil; c = nil end
    if c and c.n >= 2 and bymac[c.from] then
      r.using.cast = { from = c.from, kind = c.kind }
      bymac[c.from].using.castto = { to = r.mac, kind = c.kind }
    end
  end
end

return M
