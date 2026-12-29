-- analytics/oui: zero-RAM IEEE OUI vendor lookup.
-- Flash stores gzip'd delta-encoded oui.gz (#6, #7, #9 sections for MA-L, MA-M, MA-S/IAB);
-- unpack() expands it once per boot into sorted fixed-key files in run_dir (/tmp, tmpfs),
-- and lookup() binary-searches on disk with file:seek() so 58,500+ vendors consume 0 KB RSS.
local sys = require "jiospidown.sys"
local LENS = { 9, 7, 6 }

local M = { LENS = LENS }

local function sec_path(dir, l) return (dir or "/tmp/jiospidown") .. "/oui" .. l .. ".tsv" end

function M.is_private_mac(mac)
  local b0 = tonumber(tostring(mac or ""):match("^%s*(%x%x)"), 16)
  if not b0 then return false end
  -- bit 1 of first octet = locally administered (randomized MAC); Lua 5.1 safe
  return math.floor(b0 / 2) % 2 == 1
end

function M.pack_path(cfg)
  cfg = cfg or {}
  local cands = {
    (cfg.base or ".") .. "/oui.gz",
    (cfg.data_dir or ".") .. "/oui.gz",
    "/usr/lib/jiospidown/oui.gz",
    "/usr/share/jiospidown/oui.gz",
  }
  for _, p in ipairs(cands) do if sys.exists(p) then return p end end
  return nil
end

function M.ready(dir)
  for _, l in ipairs(LENS) do
    if not sys.exists(sec_path(dir, l)) then return false end
  end
  return true
end

local HEX_CH = "0123456789ABCDEF"

-- Pure-arithmetic hex parse/format for >31-bit keys (OpenWrt LNUM Lua 5.1 rejects >2^31-1 in %X and 32-bit strtoul truncates #9 deltas).
local function parse_hex(s)
  local n = #s
  if n == 0 then return nil end
  if n <= 7 then return tonumber(s, 16) end
  local v = 0
  for i = 1, n do
    local b = s:byte(i)
    local d
    if b >= 48 and b <= 57 then d = b - 48
    elseif b >= 65 and b <= 70 then d = b - 55
    elseif b >= 97 and b <= 102 then d = b - 87
    else return nil end
    v = v * 16 + d
  end
  return v
end

local function fmt_hex(n, len)
  if len == 6 then return string.format("%06X", n) end
  if len == 7 then return string.format("%07X", n) end
  if len == 9 then
    local hi = math.floor(n / 65536)
    return string.format("%05X%04X", hi, n - hi * 65536)
  end
  local v = math.floor(n)
  local out = {}
  for i = len, 1, -1 do
    local d = (v % 16) + 1
    out[i] = HEX_CH:sub(d, d)
    v = math.floor(v / 16)
  end
  return table.concat(out)
end

-- unpack delta-encoded lines iterator or string/file handle into dir/oui{6,7,9}.tsv
function M.unpack_lines(next_line, dir)
  local out, len, cur, lines = nil, 0, 0, 0
  local done = {}
  local function close_cur()
    if out then out:close(); done[#done + 1] = len; out = nil end
  end
  for line in next_line do
    line = line:gsub("\r?\n$", "")
    if line:sub(1, 1) == "#" then
      local m = line:match("^#(%d+)$")
      if m then
        close_cur()
        len = tonumber(m); cur = 0
        out = sys.open(sec_path(dir, len) .. ".new", "w")
      end
    elseif out then
      local t = line:find("\t", 1, true)
      if t and t > 1 then
        local d = parse_hex(line:sub(1, t - 1))
        if d then
          cur = cur + d
          out:write(fmt_hex(cur, len), "\t", line:sub(t + 1), "\n")
          lines = lines + 1
        end
      end
    end
  end
  close_cur()
  if lines < 1 then return false end
  for _, l in ipairs(done) do
    sys.rename(sec_path(dir, l) .. ".new", sec_path(dir, l))
  end
  return lines
end

function M.ensure(cfg, dir)
  dir = dir or (cfg and cfg.run_dir) or "/tmp/jiospidown"
  if M.ready(dir) then return true end
  local pack = M.pack_path(cfg)
  if not pack then return false, "no_pack" end
  local safe = pack:gsub("'", "")
  -- plain text fixture vs gzip pack
  local f, txt
  if pack:match("%.txt$") then
    f = sys.open(pack, "r")
    if not f then return false, "open" end
    local ok = M.unpack_lines(f:lines(), dir)
    f:close()
    return ok and true or false
  end
  txt = sys.sh("gzip -dc '" .. safe .. "'")
  if not txt or txt == "" then return false, "gzip" end
  local ok = M.unpack_lines(txt:gmatch("[^\n]+"), dir)
  return ok and true or false
end

local function search_file(path, keylen, k)
  local f = sys.open(path, "r")
  if not f then return nil end
  local hi = f:seek("end") or 0
  local lo = 0
  while hi - lo > 256 do
    local mid = lo + math.floor((hi - lo) / 2)
    f:seek("set", mid)
    local buf = f:read(96) or ""
    local nl = buf:find("\n", 1, true)
    local cand = nl and buf:sub(nl + 1, nl + keylen) or ""
    if #cand < keylen then
      hi = mid
    elseif cand <= k then
      lo = mid + nl
    else
      hi = mid
    end
  end
  f:seek("set", lo)
  local chunk = f:read(math.max(256, hi - lo + 128)) or ""
  f:close()
  for line in chunk:gmatch("[^\n]+") do
    if line:sub(1, keylen) == k and line:sub(keylen + 1, keylen + 1) == "\t" then
      return line:sub(keylen + 2)
    end
  end
  return nil
end

function M.lookup(dir, mac)
  local hex = tostring(mac or ""):gsub("[^0-9A-Fa-f]", ""):upper()
  if #hex ~= 12 then return { vendor = nil, source = nil } end
  if M.is_private_mac(mac) then return { vendor = nil, source = "private" } end
  for _, l in ipairs(LENS) do
    local v = search_file(sec_path(dir, l), l, hex:sub(1, l))
    if v and v ~= "" then return { vendor = v, source = "oui" } end
  end
  return { vendor = nil, source = nil }
end

return M
