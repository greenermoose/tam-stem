-- tam_stem/sha256.lua: Pure LuaJIT 2.1 SHA-256 hex digest.

local bit = require("bit")
local M = {}

local K = {
  0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
  0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
  0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
  0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
  0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
  0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
  0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
  0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2,
}

function M.hex(msg)
  local band, bor, bxor, ror, rshift, bnot = bit.band, bit.bor, bit.bxor, bit.ror, bit.rshift, bit.bnot
  local len = #msg
  local bit_len = len * 8
  local pad_len = (55 - (len % 64)) % 64
  local hi = math.floor(bit_len / 4294967296)
  local lo = bit_len % 4294967296
  local data = msg .. "\128" .. string.rep("\0", pad_len)
    .. string.char(
      band(rshift(hi, 24), 255), band(rshift(hi, 16), 255), band(rshift(hi, 8), 255), band(hi, 255),
      band(rshift(lo, 24), 255), band(rshift(lo, 16), 255), band(rshift(lo, 8), 255), band(lo, 255)
    )
  local h0, h1, h2, h3 = 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
  local h4, h5, h6, h7 = 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
  local w = {}
  for blk = 1, #data, 64 do
    for i = 0, 15 do
      local o = blk + i * 4
      local b1, b2, b3, b4 = data:byte(o, o + 3)
      w[i] = bor(bit.lshift(b1, 24), bit.lshift(b2, 16), bit.lshift(b3, 8), b4)
    end
    for i = 16, 63 do
      local s0 = bxor(ror(w[i - 15], 7), ror(w[i - 15], 18), rshift(w[i - 15], 3))
      local s1 = bxor(ror(w[i - 2], 17), ror(w[i - 2], 19), rshift(w[i - 2], 10))
      w[i] = bit.tobit(w[i - 16] + s0 + w[i - 7] + s1)
    end
    local a, b, c, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7
    for i = 0, 63 do
      local S1 = bxor(ror(e, 6), ror(e, 11), ror(e, 25))
      local ch = bxor(band(e, f), band(bnot(e), g))
      local t1 = bit.tobit(h + S1 + ch + K[i + 1] + w[i])
      local S0 = bxor(ror(a, 2), ror(a, 13), ror(a, 22))
      local maj = bxor(band(a, b), band(a, c), band(b, c))
      local t2 = bit.tobit(S0 + maj)
      h, g, f, e = g, f, e, bit.tobit(d + t1)
      d, c, b, a = c, b, a, bit.tobit(t1 + t2)
    end
    h0 = bit.tobit(h0 + a); h1 = bit.tobit(h1 + b); h2 = bit.tobit(h2 + c); h3 = bit.tobit(h3 + d)
    h4 = bit.tobit(h4 + e); h5 = bit.tobit(h5 + f); h6 = bit.tobit(h6 + g); h7 = bit.tobit(h7 + h)
  end
  local function hex32(x)
    if x < 0 then x = x + 4294967296 end
    return string.format("%08x", x)
  end
  return hex32(h0) .. hex32(h1) .. hex32(h2) .. hex32(h3)
    .. hex32(h4) .. hex32(h5) .. hex32(h6) .. hex32(h7)
end

return M
