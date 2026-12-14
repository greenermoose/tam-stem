--- Exercise real frame handling and side-effect boundaries.
local bit = require("bit")
local ffi = require("ffi")
local H = require("harness")

local ROOT = H.ROOT
local HOME = os.getenv("HOME") or ""
package.path = ROOT .. "/../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local NATIVE = ROOT .. "/src/desktop/browser"
local HOST = NATIVE .. "/native_host.lua"

local function load_host()
  local src = assert(H.read(HOST))
  src = src:gsub("^#![^\n]*\n", "\n")
  local chunk, err = loadstring(src, "@" .. HOST)
  assert(chunk, err)
  return chunk("__tam_native_host_module__")
end

local m = load_host()

ffi.cdef[[
  int pipe(int pipefd[2]);
  long write(int fd, const void *buf, unsigned long count);
  int close(int fd);
]]

-- Pure LuaJIT SHA-256 for extension key -> origin verification
local SHA256_K = {
  0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
  0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
  0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
  0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
  0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
  0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
  0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
  0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2,
}

local function sha256_hex(msg)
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
      local t1 = bit.tobit(h + S1 + ch + SHA256_K[i + 1] + w[i])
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

local T = H.suite("test_browser_native_hosts")

local function frame(value)
  local data = H.json_encode(value)
  local n = #data
  local b1 = n % 256
  local b2 = math.floor(n / 256) % 256
  local b3 = math.floor(n / 65536) % 256
  local b4 = math.floor(n / 16777216) % 256
  return string.char(b1, b2, b3, b4) .. data
end

T("extension keys match only allowed origins and owned names", function()
  local specs = {
    { "copy-url", "copy", "copy_url" },
    { "yt-dlp", "download", "ytdlp" },
  }
  for _, s in ipairs(specs) do
    local dir, action, name = s[1], s[2], s[3]
    local manifest = H.json_decode(H.read(NATIVE .. "/extensions/" .. dir .. "/manifest.json"))
    local digest = sha256_hex(H.b64decode(manifest.key)):sub(1, 32)
    local id_chars = {}
    for i = 1, 32 do
      id_chars[i] = string.char(string.byte("a") + tonumber(digest:sub(i, i), 16))
    end
    local identity = table.concat(id_chars)
    local worker = H.read(NATIVE .. "/extensions/" .. dir .. "/" .. manifest.background.service_worker)
    H.eq(m.ORIGINS[action], "chrome-extension://" .. identity .. "/")
    local has_native = false
    for _, perm in ipairs(manifest.permissions or {}) do
      if perm == "nativeMessaging" then has_native = true end
    end
    H.eq(has_native, true)
    H.ok(worker:find("org.tamlinux." .. name, 1, true) ~= nil)
    H.ok(worker:find("com.omarchy", 1, true) == nil)
  end
end)

T("valid frame is read without shell interpretation", function()
  local url = 'https://example.org/a?x=$(id)&q="'
  local raw = frame({ url = url })
  local fds = ffi.new("int[2]")
  assert(ffi.C.pipe(fds) == 0)
  ffi.C.write(fds[1], raw, #raw)
  ffi.C.close(fds[1])
  local ok, got = pcall(m.request, fds[0])
  ffi.C.close(fds[0])
  assert(ok, got)
  H.eq(got, url)
end)

T("truncated oversized and invalid frames do not call tools", function()
  local maxmsg = m.MAX_MESSAGE
  local function lenprefix(n)
    return string.char(n % 256, math.floor(n / 256) % 256,
      math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256)
  end
  local cases = {
    "", string.char(5, 0, 0, 0) .. "{}",
    lenprefix(maxmsg + 1),
    frame({ url = "bad\ncommand" }),
    frame({ url = 12 }),
    frame({ url = "a", extra = true }),
  }
  local origin = m.ORIGINS.copy
  for i, data in ipairs(cases) do
    local r = H.run({ "luajit", "-E", HOST, "copy", origin },
      { input = data, timeout = 10 })
    H.eq(r.code, 0, "case " .. i .. ": " .. r.err)
    local n = r.out:byte(1) + r.out:byte(2) * 256
      + r.out:byte(3) * 65536 + r.out:byte(4) * 16777216
    H.eq(n, #r.out - 4, "case " .. i)
    H.eq(H.json_decode(r.out:sub(5)), { copied = false }, "case " .. i)
  end
end)

T("wrong origin is refused before reading stdin", function()
  local r = H.run({ "luajit", "-E", HOST, "download", m.ORIGINS.copy },
    { input = frame({ url = "https://example.org" }), timeout = 5 })
  H.ne(r.code, 0)
  H.eq(r.out, "")
end)

T("copy passes url as stdin and stdout stays private", function()
  local calls = {}
  local real_run = m.run_tool
  m.run_tool = function(argv, opts)
    calls[#calls + 1] = { argv = argv, input = opts and opts.input }
    return { code = 0, stdout = "", stderr = "" }
  end
  local ok, result = pcall(m.handle, "copy", "a;$(id)")
  m.run_tool = real_run
  assert(ok, result)
  H.eq(result, { copied = true })
  H.eq(calls[1].argv, { "tam-copy", "--type", "text/plain" })
  H.eq(calls[1].input, "a;$(id)")
end)

T("download rejects non web urls and credentials before spawn", function()
  local spawned = false
  local real_spawn = m.spawn_detached
  m.spawn_detached = function() spawned = true end
  local errors = {}
  for _, url in ipairs({
    "file:///etc/passwd", "--exec=id",
    "https://user:secret@example.org", "http:///empty",
  }) do
    local ok = pcall(m.handle, "download", url)
    errors[#errors + 1] = ok and "ok" or "error"
  end
  m.spawn_detached = real_spawn
  H.eq(errors, { "error", "error", "error", "error" })
  H.eq(spawned, false)
end)

T("download detaches with one url argument and no browser pipe", function()
  local captured = nil
  local real_spawn = m.spawn_detached
  m.spawn_detached = function(argv) captured = argv end
  local ok, result = pcall(m.handle, "download", "https://example.org/video")
  m.spawn_detached = real_spawn
  assert(ok, result)
  H.eq(result, { accepted = true })
  H.eq({ captured[#captured - 1], captured[#captured] }, { "--download", "https://example.org/video" })
end)
