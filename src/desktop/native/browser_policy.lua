#!/usr/bin/lua5.5
-- Fixed native browser-color endpoint with explicit, preserving recovery.
--
-- Other managed policy files must be inspectable as bounded JSON, including
-- comments and trailing commas, and must not define either theme key. They are
-- never modified by this endpoint. The read-only --check is available without
-- privilege; apply repeats the preflight.

do
  local src = debug.getinfo(1, "S").source:match("^@(.*)$") or ""
  local home = os.getenv("HOME") or ""
  if src:find("/src/desktop/native/", 1, true) and home ~= "" then
    package.cpath = home .. "/.local/lib/lua/5.5/?.so;/usr/lib/lua/5.5/?.so"
  else
    package.cpath = "/usr/lib/lua/5.5/?.so"
  end
end

local bit = require("bit")
local ffi = require("ffi")

do
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  local r
  if src then
    ffi.cdef[[ char *realpath(const char *path, char *resolved_path); void free(void *ptr); ]]
    r = ffi.C.realpath(src, nil)
  end
  local resolved = (r ~= nil) and ffi.string(r) or (src or "")
  if r ~= nil then ffi.C.free(r) end
  local dir = resolved:match("^(.*)/[^/]+$") or ""
  if dir:sub(-15) == "/desktop/native" then
    package.path = dir .. "/../../../../libtam/lua/?.lua;/usr/share/tamlinux/lua/?.lua"
  else
    package.path = dir .. "/../lua/?.lua;" .. dir .. "/../share/tamlinux/lua/?.lua;/usr/share/tamlinux/lua/?.lua"
  end
end

local json = require("tam.json")
local P = require("tam.posix")

ffi.cdef[[
  unsigned int geteuid(void);
  int open(const char *pathname, int flags, ...);
  int close(int fd);
  int fsync(int fd);
  int fchmod(int fd, unsigned int mode);
  long write(int fd, const void *buf, unsigned long count);
  int mkstemp(char *tmpl);
]]

local O_RDONLY = 0
local O_DIRECTORY = P.O_DIRECTORY
local O_NOFOLLOW = P.O_NOFOLLOW
local S_ISVTX = tonumber("1000", 8)

local DIRECTORIES = {
  "/etc/chromium/policies/managed",
  "/etc/opt/chrome/policies/managed",
  "/etc/opt/edge/policies/managed",
  "/etc/brave/policies/managed",
}
local RECOVERY = "/var/lib/tamlinux/browser-recovery"
local THEME_KEYS = { BrowserThemeColor = true, BrowserColorScheme = true }

local M = {
  DIRECTORIES = DIRECTORIES,
  RECOVERY = RECOVERY,
  THEME_KEYS = THEME_KEYS,
}

-- Base64 encode/decode (strict validation)
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64_INV = {}
for i = 1, 64 do B64_INV[B64:byte(i)] = i - 1 end

local function b64encode(data)
  local out = {}
  local len = #data
  local i = 1
  while i <= len do
    local b1 = data:byte(i) or 0
    local b2 = data:byte(i + 1) or 0
    local b3 = data:byte(i + 2) or 0
    local n = b1 * 65536 + b2 * 256 + b3
    local c1 = math.floor(n / 262144) % 64 + 1
    local c2 = math.floor(n / 4096) % 64 + 1
    local c3 = math.floor(n / 64) % 64 + 1
    local c4 = n % 64 + 1
    if i + 1 > len then
      out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2) .. "=="
    elseif i + 2 > len then
      out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2) .. B64:sub(c3, c3) .. "="
    else
      out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2) .. B64:sub(c3, c3) .. B64:sub(c4, c4)
    end
    i = i + 3
  end
  return table.concat(out)
end

local function b64decode(s)
  if type(s) ~= "string" or (#s % 4) ~= 0 then error("invalid base64") end
  local out = {}
  local len = #s
  for i = 1, len, 4 do
    local a, b, c, d = s:byte(i, i + 3)
    local v1, v2 = B64_INV[a], B64_INV[b]
    if not v1 or not v2 then error("invalid base64") end
    local pad = 0
    local v3, v4
    if c == 61 and d == 61 then
      if i + 3 ~= len then error("invalid base64 padding") end
      v3, v4, pad = 0, 0, 2
    elseif d == 61 then
      if i + 3 ~= len then error("invalid base64 padding") end
      v3 = B64_INV[c]
      if not v3 then error("invalid base64") end
      v4, pad = 0, 1
    else
      v3, v4 = B64_INV[c], B64_INV[d]
      if not v3 or not v4 then error("invalid base64") end
    end
    local n = v1 * 262144 + v2 * 4096 + v3 * 64 + v4
    local o1 = math.floor(n / 65536) % 256
    local o2 = math.floor(n / 256) % 256
    local o3 = n % 256
    if pad == 2 then
      out[#out + 1] = string.char(o1)
    elseif pad == 1 then
      out[#out + 1] = string.char(o1, o2)
    else
      out[#out + 1] = string.char(o1, o2, o3)
    end
  end
  return table.concat(out)
end

-- Pure LuaJIT SHA-256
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

local function parents_of(path)
  local list = {}
  local cur = path:gsub("/+$", "")
  if cur == "" then cur = "/" end
  while true do
    list[#list + 1] = cur
    if cur == "/" or cur == "." then break end
    local next_cur = P.dirname(cur)
    if next_cur == cur then break end
    cur = next_cur
  end
  return list
end

function M.validate_directory(path, uid)
  for _, parent in ipairs(parents_of(path)) do
    local info = P.lstat(parent)
    if not info then error("Browser policy directory must have trusted ownership and permissions") end
    local bad_owner = (info.uid ~= 0 and info.uid ~= uid)
    local group_other_write = bit.band(info.mode, tonumber("022", 8)) ~= 0
    local sticky_tmp = (parent == "/tmp" and info.uid == 0 and bit.band(info.mode, S_ISVTX) ~= 0)
    if (not info.is_dir) or bad_owner or (group_other_write and not sticky_tmp) then
      error("Browser policy directory must have trusted ownership and permissions")
    end
  end
end

function M.snapshot(path, uid, limit)
  limit = limit or 65536
  if P.is_link(path) then error("Conflicting browser policy link") end
  if not P.exists(path) then return { present = false } end
  local info = P.stat(path)
  if not info or not info.is_file or info.uid ~= uid or info.size > limit then
    error("Conflicting browser policy file")
  end
  local data = assert(P.read_file(path))
  return { present = true, bytes = b64encode(data), mode = info.perm }
end

local function fsync_dir(dir)
  local fd = ffi.C.open(dir, bit.bor(O_RDONLY, O_DIRECTORY, O_NOFOLLOW))
  if fd >= 0 then
    ffi.C.fsync(fd)
    ffi.C.close(fd)
  end
end

function M.write(path, value)
  local parent = P.dirname(path)
  if not value.present then
    P.unlink(path)
  else
    local data = b64decode(value.bytes)
    if #data > 1024 * 1024 then error("Recovery record exceeds limit") end
    local tmpl = parent .. "/.tamlinux-policy-XXXXXX"
    local buf = ffi.new("char[?]", #tmpl + 1)
    ffi.copy(buf, tmpl)
    local fd = ffi.C.mkstemp(buf)
    if fd < 0 then error("mkstemp failed: " .. P.strerror()) end
    local name = ffi.string(buf)
    local ok, err = pcall(function()
      local off = 0
      local ptr = ffi.cast("const char*", data)
      while off < #data do
        local n = tonumber(ffi.C.write(fd, ptr + off, #data - off))
        if n <= 0 then error("write failed") end
        off = off + n
      end
      ffi.C.fchmod(fd, bit.band(value.mode, tonumber("777", 8)))
      ffi.C.fsync(fd)
      ffi.C.close(fd)
      fd = -1
      assert(P.rename(name, path))
    end)
    if fd >= 0 then ffi.C.close(fd) end
    P.unlink(name)
    if not ok then error(err, 0) end
  end
  fsync_dir(parent)
end

local function save(path, value)
  local body = json.encode(value, { indent = 2 }) .. "\n"
  M.write(path, { present = true, mode = tonumber("600", 8), bytes = b64encode(body) })
end
M.save = save
M.geteuid = function() return tonumber(ffi.C.geteuid()) end

local function valid_utf8(s)
  local i, len = 1, #s
  while i <= len do
    local b = s:byte(i)
    if b < 0x80 then
      i = i + 1
    elseif b >= 0xc2 and b <= 0xdf then
      local b2 = s:byte(i + 1)
      if not b2 or b2 < 0x80 or b2 > 0xbf then return false end
      i = i + 2
    elseif b >= 0xe0 and b <= 0xef then
      local b2, b3 = s:byte(i + 1, i + 2)
      if not b2 or not b3 or b2 < 0x80 or b2 > 0xbf or b3 < 0x80 or b3 > 0xbf then return false end
      if b == 0xe0 and b2 < 0xa0 then return false end
      if b == 0xed and b2 > 0x9f then return false end
      i = i + 3
    elseif b >= 0xf0 and b <= 0xf4 then
      local b2, b3, b4 = s:byte(i + 1, i + 3)
      if not b2 or not b3 or not b4 or b2 < 0x80 or b2 > 0xbf or b3 < 0x80 or b3 > 0xbf or b4 < 0x80 or b4 > 0xbf then return false end
      if b == 0xf0 and b2 < 0x90 then return false end
      if b == 0xf4 and b2 > 0x8f then return false end
      i = i + 4
    else
      return false
    end
  end
  return true
end

function M.parse_policy(data)
  if not valid_utf8(data) then error("invalid UTF-8 in policy") end
  local source = data
  local len = #source
  local cleaned = {}
  local i = 1
  local quoted, escaped = false, false
  while i <= len do
    local ch = source:sub(i, i)
    if quoted then
      cleaned[#cleaned + 1] = ch
      if escaped then escaped = false
      elseif ch == "\\" then escaped = true
      elseif ch == '"' then quoted = false end
      i = i + 1
    elseif ch == '"' then
      quoted = true
      cleaned[#cleaned + 1] = ch
      i = i + 1
    elseif source:sub(i, i + 1) == "//" then
      cleaned[#cleaned + 1] = " "
      i = i + 2
      while i <= len and source:sub(i, i) ~= "\r" and source:sub(i, i) ~= "\n" do i = i + 1 end
    elseif source:sub(i, i + 1) == "/*" then
      local endp = source:find("*/", i + 2, true)
      if not endp then error("unterminated policy comment") end
      cleaned[#cleaned + 1] = " "
      i = endp + 2
    else
      cleaned[#cleaned + 1] = ch
      i = i + 1
    end
  end

  source = table.concat(cleaned)
  len = #source
  cleaned = {}
  i = 1
  quoted, escaped = false, false
  local previous = ""
  while i <= len do
    local ch = source:sub(i, i)
    if quoted then
      cleaned[#cleaned + 1] = ch
      if escaped then escaped = false
      elseif ch == "\\" then escaped = true
      elseif ch == '"' then quoted = false end
    elseif ch == '"' then
      quoted = true
      cleaned[#cleaned + 1] = ch
    elseif ch == "," then
      local following = i + 1
      while following <= len and source:sub(following, following):match("[ \t\r\n]") do
        following = following + 1
      end
      local fc = following <= len and source:sub(following, following) or ""
      if (fc == "}" or fc == "]") and previous ~= "" and ('"0123456789]}el'):find(previous, 1, true) then
        i = i + 1
        goto continue
      end
      cleaned[#cleaned + 1] = ch
    else
      cleaned[#cleaned + 1] = ch
    end
    if not quoted and not ch:match("[ \t\r\n]") then previous = ch end
    i = i + 1
    ::continue::
  end

  local doc, err = json.decode(table.concat(cleaned), { max_depth = 128 })
  if doc == nil then error("invalid JSON: " .. tostring(err)) end
  return doc
end

function M.check_other_policies(directory, target, uid)
  local total = 0
  local entries = P.listdir(directory) or {}
  for index, name in ipairs(entries) do
    if index > 128 then
      error("Too many browser policy entries to inspect: " .. directory)
    end
    local path = directory .. "/" .. name
    if path ~= target then
      local ok, document = pcall(function()
        if P.is_link(path) then error("symbolic link") end
        if P.is_dir(path) then return nil end
        local value = M.snapshot(path, uid, 1024 * 1024)
        if not value.present then error("file disappeared") end
        local data = b64decode(value.bytes)
        total = total + #data
        if total > 4 * 1024 * 1024 then error("policy data exceeds inspection limit") end
        local doc = M.parse_policy(data)
        if type(doc) ~= "table" or json.is_array(doc) then error("expected a JSON object") end
        return doc
      end)
      if not ok then
        error("cannot inspect browser policy " .. path .. ": " .. tostring(document))
      end
      if document ~= nil then
        for k in pairs(THEME_KEYS) do
          if document[k] ~= nil then
            error("conflicting browser theme policy in " .. path .. "; review it before applying")
          end
        end
      end
    end
  end
end

function M.preflight(directories, uid)
  uid = uid or 0
  local rows = {}
  for _, directory in ipairs(directories) do
    if P.exists(directory) then
      M.validate_directory(directory, uid)
      local target = directory .. "/tamlinux-color.json"
      M.check_other_policies(directory, target, uid)
      rows[#rows + 1] = { path = target, before = M.snapshot(target, uid) }
    end
  end
  if #rows == 0 then
    error("No supported native browser policy directory is installed")
  end
  return rows
end

function M.apply(color, directories, recovery, uid)
  uid = uid or 0
  if type(color) ~= "string" or not color:match("^[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]$") then
    error("Expected one lowercase six-digit color")
  end
  local rows = M.preflight(directories, uid)
  for _, parent in ipairs(parents_of(recovery)) do
    if P.is_link(parent) then error("Redirected recovery directory") end
  end
  assert(P.makedirs(recovery, tonumber("700", 8)))
  local rst = P.stat(recovery)
  if P.is_link(recovery) or not rst or rst.uid ~= uid or bit.band(rst.mode, tonumber("077", 8)) ~= 0 then
    error("Recovery directory must be private and trusted")
  end
  local journal = assert(P.mkdtemp("color-", recovery))
  local payload = json.encode({ BrowserThemeColor = "#" .. color, BrowserColorScheme = "device" }, { sort_keys = true }) .. "\n"
  local after = { present = true, mode = tonumber("644", 8), bytes = b64encode(payload) }
  local doc = { schema = 1, status = "prepared", files = json.array(rows), after = after }
  save(journal .. "/manifest.json", doc)

  local ok, err = pcall(function()
    for _, row in ipairs(rows) do
      row.status = "writing"
      save(journal .. "/manifest.json", doc)
      M.write(row.path, after)
      row.status = "applied"
      save(journal .. "/manifest.json", doc)
    end
  end)
  if not ok then
    for i = #rows, 1, -1 do
      local row = rows[i]
      if row.status == "writing" or row.status == "applied" then
        M.write(row.path, row.before)
      end
    end
    doc.status = "restored-after-failure"
    save(journal .. "/manifest.json", doc)
    error(err, 0)
  end
  doc.status = "applied"
  save(journal .. "/manifest.json", doc)
  return journal
end

local function states_equal(a, b)
  if a.present ~= b.present then return false end
  if not a.present then return true end
  return a.bytes == b.bytes and a.mode == b.mode
end

function M.restore(journal, directories, uid)
  uid = uid or 0
  local permitted = {}
  for _, dir in ipairs(directories) do
    permitted[dir .. "/tamlinux-color.json"] = true
  end
  local value = M.snapshot(journal .. "/manifest.json", uid, 1024 * 1024)
  if not value.present then error("Recovery journal unavailable") end
  local doc = assert(json.decode(b64decode(value.bytes)))
  if type(doc) ~= "table" or doc.schema ~= 1 or type(doc.files) ~= "table" then
    error("Unlisted native recovery destination")
  end
  for _, row in ipairs(doc.files) do
    if not permitted[row.path] then error("Unlisted native recovery destination") end
  end
  for _, row in ipairs(doc.files) do
    M.validate_directory(P.dirname(row.path), uid)
    M.snapshot(row.path, uid)
  end
  for i = #doc.files, 1, -1 do
    local row = doc.files[i]
    local target = row.path
    local current = M.snapshot(target, uid)
    if not states_equal(current, row.before) then
      local digest = sha256_hex(target .. json.encode(current, { sort_keys = true }))
      local later_path = journal .. "/later-" .. digest .. ".json"
      if not P.exists(later_path) then
        save(later_path, { path = target, state = current })
      end
      M.write(target, row.before)
    end
  end
  doc.status = "restored"
  save(journal .. "/manifest.json", doc)
end

function M.main(arguments)
  if #arguments == 1 and arguments[1] == "--check" then
    M.preflight(M.DIRECTORIES)
    return
  end
  if M.geteuid() ~= 0 then
    error("Native policy changes require root authorization")
  end
  if #arguments == 1 then
    local j = M.apply(arguments[1], M.DIRECTORIES, M.RECOVERY)
    io.stdout:write(P.basename(j) .. "\n")
  elseif #arguments == 2 and arguments[1] == "--restore"
    and arguments[2]:match("^color%-[a-zA-Z0-9_%-]+$")
    and #arguments[2] >= 12 and #arguments[2] <= 70 then
    local journal = M.RECOVERY .. "/" .. arguments[2]
    M.validate_directory(M.RECOVERY, 0)
    M.validate_directory(journal, 0)
    if P.is_link(journal) then error("Redirected recovery journal") end
    M.restore(journal, M.DIRECTORIES)
  else
    error("Expected --check, COLOR or --restore JOURNAL")
  end
end

if (... == "__tam_browser_policy_module__") then
  return M
end

local ok, err = pcall(M.main, arg)
if not ok then
  local msg = tostring(err):gsub("^[^:]+:%d+:%s*", "")
  io.stderr:write("tam-theme-set-browser-policy: " .. msg .. "\n")
  os.exit(1)
end
