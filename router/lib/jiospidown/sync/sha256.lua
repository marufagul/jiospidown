-- sync/sha256: SHA-256 and HMAC-SHA256 in Lua 5.1 on nixio.bit (plan 17.5: the webhook secret
-- never appears on a command line, so the signature is computed here, not with openssl).
-- Public:
--   digest(msg) -> 32 raw bytes        hex(msg) -> 64 hex digits
--   hmac(key, msg) -> 32 raw bytes     hmac_hex(key, msg) -> 64 hex digits
--   equal(a, b) -> bool                 compare without stopping at the first difference
-- nixio.bit works on unsigned 32-bit values carried in Lua numbers; additions are reduced
-- modulo 2^32 by hand and rotations are arithmetic.
local bit = require("jiospidown.sys").bit
local band, bxor, bnot, rshift = bit.band, bit.bxor, bit.bnot, bit.rshift
local floor, char, byte, fmt = math.floor, string.char, string.byte, string.format

local M = {}
local MOD = 4294967296

local K = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local function u32(x) return x % MOD end
-- rotate right: arithmetic, since nixio.bit.lshift refuses to shift bits out of the top
local P = {}; for i = 0, 32 do P[i] = 2 ^ i end
local function rotr(x, n) local lo = x % P[n]; return (x - lo) / P[n] + lo * P[32 - n] end
local function be32(n) return char(floor(n / 16777216) % 256, floor(n / 65536) % 256, floor(n / 256) % 256, n % 256) end

local function block(H, s, i, w)
  for j = 0, 15 do
    local a, b, c, d = byte(s, i + j * 4, i + j * 4 + 3)
    w[j] = ((a * 256 + b) * 256 + c) * 256 + d
  end
  for j = 16, 63 do
    local x, y = w[j - 15], w[j - 2]
    local s0 = bxor(rotr(x, 7), rotr(x, 18), rshift(x, 3))
    local s1 = bxor(rotr(y, 17), rotr(y, 19), rshift(y, 10))
    w[j] = u32(w[j - 16] + s0 + w[j - 7] + s1)
  end
  local a, b, c, d, e, f, g, h = H[1], H[2], H[3], H[4], H[5], H[6], H[7], H[8]
  for j = 0, 63 do
    local S1 = bxor(rotr(e, 6), rotr(e, 11), rotr(e, 25))
    local ch = bxor(band(e, f), band(u32(bnot(e)), g))
    local t1 = u32(h + S1 + ch + K[j + 1] + w[j])
    local S0 = bxor(rotr(a, 2), rotr(a, 13), rotr(a, 22))
    local maj = bxor(band(a, b), band(a, c), band(b, c))
    local t2 = u32(S0 + maj)
    h, g, f, e, d, c, b, a = g, f, e, u32(d + t1), c, b, a, u32(t1 + t2)
  end
  H[1], H[2], H[3], H[4] = u32(H[1] + a), u32(H[2] + b), u32(H[3] + c), u32(H[4] + d)
  H[5], H[6], H[7], H[8] = u32(H[5] + e), u32(H[6] + f), u32(H[7] + g), u32(H[8] + h)
end

function M.digest(msg)
  msg = tostring(msg)
  local len = #msg
  local pad = 64 - ((len + 9) % 64); if pad == 64 then pad = 0 end
  local bits = len * 8
  local s = msg .. "\128" .. string.rep("\0", pad) .. be32(floor(bits / MOD)) .. be32(bits % MOD)
  local H = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 }
  local w = {}
  for i = 1, #s, 64 do block(H, s, i, w) end
  local out = {}
  for i = 1, 8 do out[i] = be32(H[i]) end
  return table.concat(out)
end

local function tohex(s) return (s:gsub(".", function(c) return fmt("%02x", byte(c)) end)) end
function M.hex(msg) return tohex(M.digest(msg)) end

function M.hmac(key, msg)
  key = tostring(key)
  if #key > 64 then key = M.digest(key) end
  key = key .. string.rep("\0", 64 - #key)
  local ik, ok = {}, {}
  for i = 1, 64 do local k = byte(key, i); ik[i] = char(bxor(k, 0x36)); ok[i] = char(bxor(k, 0x5c)) end
  return M.digest(table.concat(ok) .. M.digest(table.concat(ik) .. tostring(msg)))
end
function M.hmac_hex(key, msg) return tohex(M.hmac(key, msg)) end

function M.equal(a, b)
  if type(a) ~= "string" or type(b) ~= "string" then return false end
  local d = #a == #b and 0 or 1
  for i = 1, #b do if byte(a, i) ~= byte(b, i) then d = d + 1 end end
  return d == 0
end

return M
