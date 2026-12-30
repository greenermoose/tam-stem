#!/usr/bin/env lua5.5
-- Fixed native DNS checkpoints; archive later values before explicit restore.

do
  local src = debug.getinfo(1, "S").source:match("^@(.*)$") or ""
  local home = os.getenv("HOME") or ""
  if src:find("/src/commands/tam-dns/", 1, true) and home ~= "" then
    package.cpath = home .. "/.local/lib/lua/5.5/?.so;/usr/lib/lua/5.5/?.so"
  else
    package.cpath = "/usr/lib/lua/5.5/?.so"
  end
end

local bit = require("bit")
local ffi = require("ffi")

do
  -- Trusted module path setup for privileged (-E) and checkout execution.
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  if src then
    ffi.cdef[[ char *realpath(const char *path, char *resolved_path); void free(void *ptr); ]]
    local r = ffi.C.realpath(src, nil)
    local resolved = r ~= nil and ffi.string(r) or src
    if r ~= nil then ffi.C.free(r) end
    local dir = resolved:match("^(.*)/[^/]+$") or "."
    if dir:sub(-17) == "/commands/tam-dns" then
      package.path = dir .. "/../../../../libtam/lua/?.lua;/usr/share/tamlinux/lua/?.lua"
    else
      package.path = dir .. "/../lua/?.lua;/usr/share/tamlinux/lua/?.lua"
    end
  end
end

local json = require("tam.json")
local posix = require("tam.posix")

ffi.cdef[[
int fchown(int fd, unsigned int owner, unsigned int group);
]]

local M = {}

M.BASE = "/var/lib/tamlinux/network-recovery"
M.FILES = { "/etc/NetworkManager/conf.d/20-tamlinux-dns.conf", "/etc/systemd/resolved.conf" }
M.FIELDS = { "ipv4.ignore-auto-dns", "ipv4.dns", "ipv6.ignore-auto-dns", "ipv6.dns" }
M.TYPES = { ["802-3-ethernet"] = true, ["802-11-wireless"] = true }
M.UNITS = { "NetworkManager.service", "systemd-resolved.service" }
M.MAX_FILE = 128 * 1024
M.MAX_RECORD = 4 * 1024 * 1024

local function is_uuid(s)
  if type(s) ~= "string" then return false end
  return s:match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$") ~= nil
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64_REV = {}
for i = 1, 64 do B64_REV[B64:byte(i)] = i - 1 end

local function b64encode(data)
  local out = {}
  local len = #data
  for i = 1, len, 3 do
    local a = data:byte(i)
    local b = data:byte(i + 1)
    local c = data:byte(i + 2)
    local n = bit.lshift(a, 16) + bit.lshift(b or 0, 8) + (c or 0)
    out[#out + 1] = B64:sub(bit.band(bit.rshift(n, 18), 63) + 1, bit.band(bit.rshift(n, 18), 63) + 1)
    out[#out + 1] = B64:sub(bit.band(bit.rshift(n, 12), 63) + 1, bit.band(bit.rshift(n, 12), 63) + 1)
    out[#out + 1] = b and B64:sub(bit.band(bit.rshift(n, 6), 63) + 1, bit.band(bit.rshift(n, 6), 63) + 1) or "="
    out[#out + 1] = c and B64:sub(bit.band(n, 63) + 1, bit.band(n, 63) + 1) or "="
  end
  return table.concat(out)
end

local function b64decode(str)
  if type(str) ~= "string" or (#str % 4) ~= 0 then
    error("Invalid base64 encoding", 0)
  end
  local out = {}
  local len = #str
  for i = 1, len, 4 do
    local c1, c2, c3, c4 = str:byte(i, i + 3)
    local v1, v2 = B64_REV[c1], B64_REV[c2]
    if not v1 or not v2 then error("Invalid base64 encoding", 0) end
    local v3 = (c3 == 61) and nil or B64_REV[c3]
    local v4 = (c4 == 61) and nil or B64_REV[c4]
    if (c3 ~= 61 and not v3) or (c4 ~= 61 and not v4) then error("Invalid base64 encoding", 0) end
    if c3 == 61 and c4 ~= 61 then error("Invalid base64 encoding", 0) end
    if (c3 == 61 or c4 == 61) and i + 3 < len then error("Invalid base64 encoding", 0) end
    local n = bit.lshift(v1, 18) + bit.lshift(v2, 12) + bit.lshift(v3 or 0, 6) + (v4 or 0)
    out[#out + 1] = string.char(bit.band(bit.rshift(n, 16), 255))
    if c3 ~= 61 then out[#out + 1] = string.char(bit.band(bit.rshift(n, 8), 255)) end
    if c4 ~= 61 then out[#out + 1] = string.char(bit.band(n, 255)) end
  end
  return table.concat(out)
end

local function deep_equal(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k, v in pairs(a) do if not deep_equal(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

function M.encoded(value)
  return json.encode(value, { compact = true, sort_keys = true })
end

function M.digest(bytes)
  local res = posix.run({ "/usr/bin/sha256sum" }, { stdin = bytes, timeout = 30 })
  if res.code ~= 0 then error("sha256sum failed", 0) end
  return res.stdout:match("^(%x+)")
end

function M.trusted(path, uid, private)
  local info = posix.lstat(path)
  if not info then error("Missing DNS recovery/settings object: " .. path, 0) end
  if info.uid ~= uid or info.is_link or info.perm > tonumber("777", 8) then
    error("Untrusted DNS recovery/settings object", 0)
  end
  if private and (not info.is_dir or bit.band(info.perm, tonumber("077", 8)) ~= 0) then
    error("DNS recovery directory must be private", 0)
  end
  return info
end

function M.parents(path)
  local cur = posix.dirname(posix.abspath(path))
  while true do
    if posix.is_link(cur) then
      error("Redirected DNS recovery/settings parent", 0)
    end
    local parent = posix.dirname(cur)
    if parent == cur then break end
    cur = parent
  end
end

local function fstat_fd(fd)
  local st = ffi.new("struct stat")
  if ffi.C.fstat(fd, st) ~= 0 then error("fstat failed: " .. posix.strerror(), 0) end
  local m = tonumber(st.st_mode)
  return {
    mode = m,
    perm = bit.band(m, 0xfff),
    uid = tonumber(st.st_uid),
    gid = tonumber(st.st_gid),
    dev = tonumber(st.st_dev),
    ino = tonumber(st.st_ino),
    size = tonumber(st.st_size),
    mtime_sec = tonumber(st.st_mtim.tv_sec),
    mtime_nsec = tonumber(st.st_mtim.tv_nsec),
    ctime_sec = tonumber(st.st_ctim.tv_sec),
    ctime_nsec = tonumber(st.st_ctim.tv_nsec),
    is_file = bit.band(m, posix.S_IFMT) == posix.S_IFREG,
  }
end

function M.read(path, uid, limit)
  limit = limit or M.MAX_RECORD
  M.parents(path)
  local info = M.trusted(path, uid)
  if not info.is_file or info.size > limit then
    error("Expected bounded regular DNS file", 0)
  end
  local fd = ffi.C.open(path, bit.bor(posix.O_RDONLY, posix.O_NOFOLLOW))
  if fd < 0 then error("Cannot open DNS file: " .. posix.strerror(), 0) end
  local ok, result = pcall(function()
    local actual = fstat_fd(fd)
    local chunks, total = {}, 0
    local buf = ffi.new("char[16384]")
    while total <= limit do
      local n = tonumber(ffi.C.read(fd, buf, math.min(16384, limit + 1 - total)))
      if n == 0 then break end
      if n < 0 then
        if ffi.errno() ~= posix.EINTR then error("read failed: " .. posix.strerror(), 0) end
      else
        chunks[#chunks + 1] = ffi.string(buf, n)
        total = total + n
      end
    end
    local data = table.concat(chunks)
    local after = fstat_fd(fd)
    if info.dev ~= actual.dev or info.ino ~= actual.ino
        or actual.size ~= after.size
        or actual.mtime_sec ~= after.mtime_sec or actual.mtime_nsec ~= after.mtime_nsec
        or actual.ctime_sec ~= after.ctime_sec or actual.ctime_nsec ~= after.ctime_nsec
        or #data ~= actual.size or #data > limit then
      error("DNS file changed during capture", 0)
    end
    return data
  end)
  ffi.C.close(fd)
  if not ok then error(result, 0) end
  return result
end

function M.sync(path)
  local fd = ffi.C.open(path, bit.bor(posix.O_RDONLY, posix.O_DIRECTORY, posix.O_NOFOLLOW))
  if fd < 0 then error("Cannot open directory for sync: " .. posix.strerror(), 0) end
  local rc = ffi.C.fsync(fd)
  local err = posix.strerror()
  ffi.C.close(fd)
  if rc ~= 0 then error("fsync failed: " .. err, 0) end
end

function M.publish(path, data, mode, gid)
  mode = mode or tonumber("600", 8)
  M.parents(path)
  local parent = posix.dirname(path)
  local ok_dir, derr = posix.makedirs(parent)
  if not ok_dir then error("Cannot create directory: " .. tostring(derr), 0) end
  local tmpl = parent .. "/.dns-XXXXXX"
  local buf = ffi.new("char[?]", #tmpl + 1)
  ffi.copy(buf, tmpl)
  local fd = ffi.C.mkstemp(buf)
  if fd < 0 then error("mkstemp failed: " .. posix.strerror(), 0) end
  local tmp = ffi.string(buf)
  local ok, err = pcall(function()
    local ptr = ffi.cast("const char *", data)
    local rem, off = #data, 0
    while rem > 0 do
      local n = tonumber(ffi.C.write(fd, ptr + off, rem))
      if n < 0 then
        if ffi.errno() ~= posix.EINTR then error("write failed: " .. posix.strerror(), 0) end
      else
        off = off + n
        rem = rem - n
      end
    end
    if gid ~= nil then
      if ffi.C.fchown(fd, 0xffffffff, gid) ~= 0 then error("fchown failed: " .. posix.strerror(), 0) end
    end
    if ffi.C.fchmod(fd, mode) ~= 0 then error("fchmod failed: " .. posix.strerror(), 0) end
    if ffi.C.fsync(fd) ~= 0 then error("fsync failed: " .. posix.strerror(), 0) end
    ffi.C.close(fd)
    fd = -1
    if ffi.C.rename(tmp, path) ~= 0 then error("rename failed: " .. posix.strerror(), 0) end
    M.sync(parent)
  end)
  if fd >= 0 then ffi.C.close(fd) end
  if not ok then
    ffi.C.unlink(tmp)
    error(err, 0)
  end
end

function M.save(path, value)
  local data = M.encoded(value) .. "\n"
  if #data > M.MAX_RECORD then error("DNS record exceeds limit", 0) end
  M.publish(path, data)
end

function M.directory(base, uid)
  base = base or M.BASE
  uid = uid or 0
  M.parents(base)
  local ok_dir, derr = posix.makedirs(base, tonumber("700", 8))
  if not ok_dir then error("Cannot create recovery dir: " .. tostring(derr), 0) end
  M.trusted(base, uid, true)
  local lock = base .. "/.lock"
  local fd = ffi.C.open(lock, bit.bor(posix.O_CREAT, posix.O_RDWR, posix.O_NOFOLLOW), ffi.cast("int", tonumber("600", 8)))
  if fd < 0 then error("Cannot open DNS lock: " .. posix.strerror(), 0) end
  local ok, err = pcall(function()
    local st = fstat_fd(fd)
    if st.uid ~= uid or not st.is_file then error("Untrusted DNS lock", 0) end
  end)
  ffi.C.close(fd)
  if not ok then error(err, 0) end
  return base
end

function M.snapshot(path, uid)
  M.parents(path)
  if not posix.exists(path) and not posix.is_link(path) then
    return { present = false }
  end
  local info = M.trusted(path, uid)
  local data = M.read(path, uid, M.MAX_FILE)
  return {
    present = true,
    bytes = b64encode(data),
    sha256 = M.digest(data),
    mode = info.perm,
    gid = info.gid,
  }
end

function M.systemd_booted()
  return posix.is_dir("/run/systemd/system")
end

local Provider = {}
Provider.__index = Provider

function M.new_provider()
  return setmetatable({}, Provider)
end

function Provider:run(tool, args, check)
  if check == nil then check = true end
  local argv = { "/usr/bin/" .. tool }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  local res = posix.run(argv, { env = { PATH = "/usr/bin:/bin", LC_ALL = "C" }, clear_env = true, timeout = 30 })
  if check and res.code ~= 0 then
    error({ kind = "CalledProcessError", message = tool .. " failed (" .. res.code .. "): " .. res.stderr }, 0)
  end
  return res
end

function Provider:profiles()
  local out = self:run("nmcli", { "-t", "-e", "no", "-f", "UUID,TYPE", "connection", "show" }).stdout
  local result, count = {}, 0
  for row in (out .. "\n"):gmatch("(.-)\r?\n") do
    if row ~= "" then
      local uuid, kind = row:match("^([^:]+):(.*)$")
      if not uuid or not is_uuid(uuid) or result[uuid] then
        error("Invalid native connection inventory", 0)
      end
      if M.TYPES[kind] then
        local fields = {}
        for _, field in ipairs(M.FIELDS) do
          local v = self:run("nmcli", { "-e", "no", "-g", field, "connection", "show", "uuid", uuid }).stdout
          fields[field] = (v:gsub("\n+$", ""))
        end
        result[uuid] = { type = kind, fields = fields }
        count = count + 1
        if count > 256 then error("DNS connection limit exceeded", 0) end
      end
    end
  end
  return result
end

function Provider:profile(uuid)
  local kind = (self:run("nmcli", { "-g", "connection.type", "connection", "show", "uuid", uuid }).stdout:gsub("^%s+", ""):gsub("%s+$", ""))
  local fields = {}
  for _, field in ipairs(M.FIELDS) do
    local v = self:run("nmcli", { "-e", "no", "-g", field, "connection", "show", "uuid", uuid }).stdout
    fields[field] = (v:gsub("\n+$", ""))
  end
  return { type = kind, fields = fields }
end

function Provider:units()
  local result = {}
  if not M.systemd_booted() then
    -- OpenRC and runit: NetworkManager answers for itself, and there is no resolved.
    local out = self:run("nmcli", { "-t", "-f", "RUNNING", "general" }, false).stdout
    result["NetworkManager.service"] = out:match("^%s*running%s*$") and "active" or "inactive"
    result["systemd-resolved.service"] = "inactive"
    return result
  end
  for _, unit in ipairs(M.UNITS) do
    local val = (self:run("systemctl", { "is-active", unit }, false).stdout:gsub("^%s+", ""):gsub("%s+$", ""))
    if val ~= "active" and val ~= "inactive" then
      error("Required native DNS service owner is unavailable", 0)
    end
    result[unit] = val
  end
  return result
end

function Provider:modify(uuid, fields)
  local args = { "connection", "modify", "uuid", uuid }
  for _, field in ipairs(M.FIELDS) do
    args[#args + 1] = field
    args[#args + 1] = fields[field]
  end
  self:run("nmcli", args)
end

function Provider:reload(units)
  if units["NetworkManager.service"] == "active" then
    self:run("nmcli", { "general", "reload", "conf" })
    local out = self:run("nmcli", { "-t", "-e", "no", "-f", "DEVICE,TYPE,STATE", "device", "status" }).stdout
    for row in (out .. "\n"):gmatch("(.-)\r?\n") do
      if row ~= "" then
        local parts = {}
        for tok in (row .. ":"):gmatch("([^:]*):") do parts[#parts + 1] = tok end
        if #parts ~= 3 then error("Invalid native device inventory", 0) end
        local device, kind, state = parts[1], parts[2], parts[3]
        if (kind == "wifi" or kind == "ethernet") and state == "connected" then
          if #device < 1 or #device > 64 or not device:match("^[A-Za-z0-9][A-Za-z0-9_.-]*$") then
            error("Invalid native device name", 0)
          end
          self:run("nmcli", { "device", "reapply", device })
        end
      end
    end
  end
  if units["systemd-resolved.service"] == "active" then
    self:run("systemctl", { "reload-or-restart", "systemd-resolved.service" })
  elseif self:units()["systemd-resolved.service"] == "active" then
    self:run("systemctl", { "stop", "systemd-resolved.service" })
  end
  if units["NetworkManager.service"] == "active" then
    self:run("nmcli", { "general", "reload", "dns-full" })
  end
end

local function key_set_eq(tbl, expected)
  if type(tbl) ~= "table" then return false end
  local count = 0
  for k in pairs(tbl) do
    if not expected[k] then return false end
    count = count + 1
  end
  local exp_count = 0
  for _ in pairs(expected) do exp_count = exp_count + 1 end
  return count == exp_count
end

function M.validate(value, files)
  local file_set = {}
  for _, p in ipairs(files) do file_set[p] = true end
  if type(value) ~= "table"
      or not key_set_eq(value, { files = true, profiles = true, units = true })
      or not key_set_eq(value.files, file_set) then
    error("Unlisted native DNS destination", 0)
  end
  for _, item in pairs(value.files) do
    if key_set_eq(item, { present = true }) and item.present == false then
      -- absent file
    else
      if not key_set_eq(item, { present = true, bytes = true, sha256 = true, mode = true, gid = true })
          or item.present ~= true
          or type(item.mode) ~= "number" or math.floor(item.mode) ~= item.mode or item.mode < 0 or item.mode > tonumber("777", 8)
          or type(item.gid) ~= "number" or math.floor(item.gid) ~= item.gid or item.gid < 0 or item.gid >= 4294967296 then
        error("Invalid native DNS file state", 0)
      end
      local data = b64decode(item.bytes)
      if #data > M.MAX_FILE or M.digest(data) ~= item.sha256 then
        error("DNS original bytes failed verification", 0)
      end
    end
  end
  if type(value.profiles) ~= "table" then error("Invalid DNS connection inventory", 0) end
  local pcount = 0
  local field_set = {}
  for _, f in ipairs(M.FIELDS) do field_set[f] = true end
  for uuid, row in pairs(value.profiles) do
    pcount = pcount + 1
    if pcount > 256 then error("Invalid DNS connection inventory", 0) end
    if not is_uuid(uuid) or not key_set_eq(row, { type = true, fields = true })
        or not M.TYPES[row.type] or not key_set_eq(row.fields, field_set) then
      error("Invalid DNS connection fields", 0)
    end
    for name, text in pairs(row.fields) do
      if type(text) ~= "string" or #text > 8192 or text:find("[%z\r\n]") then
        error("Invalid bounded DNS value", 0)
      end
      if name:sub(-15) == "ignore-auto-dns" and text ~= "yes" and text ~= "no" then
        error("Invalid DNS automatic setting", 0)
      end
    end
  end
  local unit_set = {}
  for _, u in ipairs(M.UNITS) do unit_set[u] = true end
  if not key_set_eq(value.units, unit_set) then
    error("Invalid native DNS service state", 0)
  end
  for _, v in pairs(value.units) do
    if v ~= "active" and v ~= "inactive" then
      error("Invalid native DNS service state", 0)
    end
  end
end

function M.observe(files, provider, uid)
  local fmap = {}
  for _, p in ipairs(files) do fmap[p] = M.snapshot(p, uid) end
  local result = { files = fmap, profiles = provider:profiles(), units = provider:units() }
  M.validate(result, files)
  return result
end

function M.preserve(base, files, provider, uid)
  base = base or M.BASE
  files = files or M.FILES
  provider = provider or M.new_provider()
  uid = uid or 0
  base = M.directory(base, uid)
  local before = M.observe(files, provider, uid)
  if not deep_equal(M.observe(files, provider, uid), before) then
    error("DNS settings changed during capture; stop writers and retry", 0)
  end
  local journal, derr = posix.mkdtemp("dns.", base)
  if not journal then error("mkdtemp failed: " .. tostring(derr), 0) end
  local doc = {
    schema = 1,
    kind = "dns-checkpoint",
    before = before,
    beforeSha256 = M.digest(M.encoded(before)),
  }
  M.save(journal .. "/checkpoint.json", doc)
  local tsv = {}
  for uuid, row in pairs(before.profiles) do
    tsv[#tsv + 1] = uuid .. ":" .. row.type .. "\n"
  end
  M.publish(journal .. "/connections.tsv", table.concat(tsv))
  return journal
end

function M.load(journal, base, files, uid)
  local jname = posix.basename(journal)
  if posix.dirname(journal) ~= base or #jname < 10 or #jname > 36 or not jname:match("^dns%.[A-Za-z0-9_-]+$") then
    error("Expected a named DNS checkpoint under the fixed recovery directory", 0)
  end
  M.parents(journal)
  M.trusted(journal, uid, true)
  local raw = M.read(journal .. "/checkpoint.json", uid)
  local doc = json.decode(raw, { strict_keys = true })
  if type(doc) ~= "table" or doc.schema ~= 1 or doc.kind ~= "dns-checkpoint"
      or M.digest(M.encoded(doc.before)) ~= doc.beforeSha256 then
    error("Invalid or changed original DNS checkpoint", 0)
  end
  M.validate(doc.before, files)
  return doc
end

function M.restore(journal, base, files, provider, uid)
  base = base or M.BASE
  files = files or M.FILES
  provider = provider or M.new_provider()
  uid = uid or 0
  local doc = M.load(journal, base, files, uid)
  local original = doc.before
  local current = M.observe(files, provider, uid)
  for uuid, row in pairs(original.profiles) do
    if not current.profiles[uuid] or current.profiles[uuid].type ~= row.type then
      error("Original NetworkManager connection is missing or has changed type", 0)
    end
  end
  local archive = journal .. "/later-" .. M.digest(M.encoded(current)) .. ".json"
  local later = { schema = 1, state = current }
  if posix.exists(archive) or posix.is_link(archive) then
    if not deep_equal(json.decode(M.read(archive, uid)), later) then
      error("Existing later DNS archive is corrupt; no settings changed", 0)
    end
  else
    M.save(archive, later)
  end
  M.save(journal .. "/restore.json", { schema = 1, status = "restoring" })
  if not deep_equal(M.observe(files, provider, uid), current) then
    error("DNS settings changed after archival; retry to preserve the newer values", 0)
  end
  for _, path in ipairs(files) do
    if not deep_equal(M.snapshot(path, uid), current.files[path]) then
      error("DNS file changed after archival; retry to preserve its newer values", 0)
    end
    local item = original.files[path]
    if item.present then
      M.publish(path, b64decode(item.bytes), item.mode, item.gid)
    elseif posix.exists(path) then
      assert(posix.unlink(path))
      M.sync(posix.dirname(path))
    end
  end
  for uuid, row in pairs(original.profiles) do
    if not deep_equal(provider:profile(uuid), current.profiles[uuid]) then
      error("DNS connection changed after archival; retry to preserve its newer values", 0)
    end
    provider:modify(uuid, row.fields)
  end
  provider:reload(original.units)
  local after = M.observe(files, provider, uid)
  local profiles_ok = true
  for uuid, row in pairs(original.profiles) do
    if not deep_equal(after.profiles[uuid], row) then profiles_ok = false; break end
  end
  if not deep_equal(after.files, original.files) or not deep_equal(after.units, original.units) or not profiles_ok then
    error("DNS restore did not reach the recorded settings; original and later values remain saved", 0)
  end
  M.save(journal .. "/restore.json", { schema = 1, status = "restored" })
  return { status = "restored", journal = journal, laterValuesArchived = true }
end

function M.main(argv)
  local ok, err = pcall(function()
    if posix.getuid() ~= 0 then
      error("Native DNS recovery requires explicit root authorization", 0)
    end
    local action = argv[1]
    if action == "directory" and #argv == 1 then
      print(M.directory())
    elseif action == "preserve" and #argv == 1 then
      print(M.preserve())
    elseif action == "restore" and #argv == 2 then
      print(json.encode(M.restore(argv[2])))
    else
      error("Expected directory, preserve, or restore CHECKPOINT", 0)
    end
  end)
  if not ok then
    local msg = type(err) == "table" and err.message or tostring(err)
    io.stderr:write("tam-dns: " .. msg .. "\n")
    return 1
  end
  return 0
end

if not pcall(debug.getlocal, 4, 1) then
  os.exit(M.main(arg))
end

return M
