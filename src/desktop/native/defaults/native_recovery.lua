#!/usr/bin/env lua5.5
-- Finite user-settings checkpoints; preserve later writes before restoring.
--
-- Stop settings writers before preserve/restore. Links are saved without following
-- them.

local bit = require("bit")
local ffi = require("ffi")

do
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  ffi.cdef[[ char *realpath(const char *path, char *resolved_path); void free(void *ptr); ]]
  local r = src and ffi.C.realpath(src, nil) or nil
  local resolved = r ~= nil and ffi.string(r) or (src or "")
  if r ~= nil then ffi.C.free(r) end
  local dir = resolved:match("^(.*)/[^/]+$") or ""
  if dir:sub(-24) == "/desktop/native/defaults" then
    package.path = dir .. "/../../../../../libtam/lua/?.lua;/usr/share/tamlinux/lua/?.lua;" .. package.path
  else
    package.path = dir .. "/../../lua/?.lua;/usr/share/tamlinux/lua/?.lua;" .. package.path
  end
end

local json = require("tam.json")
local P = require("tam.posix")
local sha256 = require("tam.sha256")

pcall(ffi.cdef, "struct timespec { long tv_sec; long tv_nsec; };")
ffi.cdef[[
  unsigned int getuid(void);
  int open(const char *pathname, int flags, ...);
  int close(int fd);
  int fsync(int fd);
  int fchmod(int fd, unsigned int mode);
  int chmod(const char *pathname, unsigned int mode);
  int rmdir(const char *pathname);
  long read(int fd, void *buf, unsigned long count);
  long write(int fd, const void *buf, unsigned long count);
  int mkstemp(char *tmpl);
  int clock_gettime(int clk_id, struct timespec *tp);
]]

local O_RDONLY = 0
local O_DIRECTORY = P.O_DIRECTORY
local O_NOFOLLOW = P.O_NOFOLLOW

local M = {}

M.MAX_FILE = 64 * 1024 * 1024
M.MAX_TOTAL = 1024 * 1024 * 1024
M.MAX_ENTRIES = 20000
M.MAX_RECORD = 16 * 1024 * 1024
M.MAX_VAULTS = 32
M.MAX_SETTINGS_SOURCES = 8
M.MANIFEST = nil

local function deep_eq(a, b)
  if type(a) ~= type(b) then return false end
  if type(a) ~= "table" then return a == b end
  for k, v in pairs(a) do
    if not deep_eq(v, b[k]) then return false end
  end
  for k in pairs(b) do
    if a[k] == nil then return false end
  end
  return true
end

local function parents_of(path)
  local list = {}
  local cur = P.dirname(path)
  while true do
    list[#list + 1] = cur
    if cur == "/" or cur == "." then break end
    local nxt = P.dirname(cur)
    if nxt == cur then break end
    cur = nxt
  end
  return list
end

local function is_relative_to(path, base)
  local b = base:gsub("/+$", "")
  if b == "" then b = "/" end
  local p = path:gsub("/+$", "")
  if p == "" then p = "/" end
  if p == b then return true end
  if b == "/" then return p:sub(1, 1) == "/" end
  return p:sub(1, #b + 1) == b .. "/"
end

local function path_depth(p)
  local n = 0
  for _ in p:gmatch("[^/]+") do n = n + 1 end
  return n
end

local function has_dotdot(p)
  for seg in p:gmatch("[^/]+") do
    if seg == ".." then return true end
  end
  return false
end

function M.digest(data)
  return sha256.hex(data)
end

function M.trusted(path, directory)
  local info = P.lstat(path)
  if not info then error("stat failed: " .. tostring(path)) end
  if info.uid ~= tonumber(ffi.C.getuid()) then
    error("Recovery owner mismatch: " .. tostring(path))
  end
  if directory and (not info.is_dir or bit.band(info.mode, tonumber("077", 8)) ~= 0) then
    error("Recovery directory must be private: " .. tostring(path))
  end
  return info
end

function M.parents(path)
  for _, p in ipairs(parents_of(path)) do
    if P.is_link(p) then
      error("Redirected settings parent: " .. tostring(path))
    end
  end
end

function M.sync(directory)
  local fd = ffi.C.open(directory, bit.bor(O_RDONLY, O_DIRECTORY, O_NOFOLLOW))
  if fd >= 0 then
    ffi.C.fsync(fd)
    ffi.C.close(fd)
  end
end

function M.publish(path, data, mode)
  mode = mode or tonumber("600", 8)
  M.parents(path)
  local parent = P.dirname(path)
  assert(P.makedirs(parent, tonumber("700", 8)))
  local tmpl = parent .. "/.tamlinux-recovery-XXXXXX"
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
    ffi.C.fchmod(fd, mode)
    ffi.C.fsync(fd)
    ffi.C.close(fd)
    fd = -1
    assert(P.rename(name, path))
    M.sync(parent)
  end)
  if fd >= 0 then ffi.C.close(fd) end
  P.unlink(name)
  if not ok then error(err, 0) end
end

function M.save(path, doc)
  local data = json.encode(doc, { indent = 2, sort_keys = true }) .. "\n"
  if #data > M.MAX_RECORD then
    error("Recovery record exceeds limit")
  end
  M.publish(path, data, tonumber("600", 8))
end

function M.read(path, limit)
  M.parents(path)
  local info = M.trusted(path)
  if not info.is_file or info.size > limit then
    error("Expected bounded regular recovery/settings file")
  end
  local fd = ffi.C.open(path, bit.bor(O_RDONLY, O_NOFOLLOW))
  if fd < 0 then error("open failed: " .. P.strerror()) end
  local chunks, total = {}, 0
  local buf = ffi.new("char[16384]")
  local ok, err = pcall(function()
    while total <= limit do
      local n = tonumber(ffi.C.read(fd, buf, math.min(16384, limit + 1 - total)))
      if n < 0 then error("read failed: " .. P.strerror()) end
      if n == 0 then break end
      chunks[#chunks + 1] = ffi.string(buf, n)
      total = total + n
    end
    if total > limit then error("File changed while reading") end
  end)
  ffi.C.close(fd)
  if not ok then error(err, 0) end
  return table.concat(chunks)
end

local function relative(value)
  if type(value) ~= "string" or value == "" or value:sub(1, 1) == "/" or has_dotdot(value) then
    error("Invalid relative recovery path")
  end
  return value
end

local function manifest_bytes()
  if type(M.MANIFEST) == "table" and M.MANIFEST.read_bytes then
    return M.MANIFEST:read_bytes()
  end
  return assert(P.read_file(tostring(M.MANIFEST)))
end

local function settings_sources(locations)
  local allowed = { "settingsSource" }
  for i = 1, M.MAX_SETTINGS_SOURCES - 1 do allowed[#allowed + 1] = "settingsSource" .. tostring(i) end
  local found = {}
  for k in pairs(locations) do
    if k:sub(1, 14) == "settingsSource" then found[k] = true end
  end
  local out = {}
  local count = 0
  for _ in pairs(found) do count = count + 1 end
  for i = 1, count do
    local k = allowed[i]
    if not k or not found[k] then error("Invalid settings source roots") end
    out[#out + 1] = k
  end
  return out
end

function M.selections(locations)
  local manifest = assert(json.decode(manifest_bytes()))
  local selected = {}
  for _, item in ipairs(manifest.paths or {}) do selected[#selected + 1] = item end
  for _, name in ipairs(settings_sources(locations)) do
    for _, item in ipairs(manifest.paths or {}) do
      if item.root == "config" then
        selected[#selected + 1] = { root = name, path = item.path, exclude = item.exclude }
      end
    end
  end
  local entries = {}
  for _, item in ipairs(selected) do
    local root = tostring(locations[item.root] or "")
    if root:sub(1, 1) ~= "/" then error("Recovery roots must be absolute") end
    if has_dotdot(root) then error("Recovery roots must not contain parent traversal") end
    local path = (root == "/" and "" or root:gsub("/+$", "")) .. "/" .. relative(item.path)
    local excluded = json.array({})
    for _, ex in ipairs(item.exclude or {}) do
      excluded[#excluded + 1] = path .. "/" .. relative(ex)
    end
    entries[#entries + 1] = { path = path, exclude = excluded }
  end
  for i = 1, #entries do
    for j = i + 1, #entries do
      local a, b = entries[i].path, entries[j].path
      if a == b or is_relative_to(a, b) or is_relative_to(b, a) then
        error("Recovery scopes overlap; select distinct HOME/XDG roots")
      end
    end
  end
  return manifest, entries
end

function M.capture(entries, blobs)
  local result = {}
  local count = 0
  local total = 0
  local function visit(path, excluded_set)
    if excluded_set[path] then return end
    if count >= M.MAX_ENTRIES then error("Settings entry limit exceeded") end
    M.parents(path)
    if not P.exists(path) and not P.is_link(path) then
      result[path] = { kind = "absent" }
      count = count + 1
      return
    end
    local info = M.trusted(path)
    if not info.is_link and info.perm > tonumber("777", 8) then
      error("Unsupported special settings permissions: " .. path)
    end
    if info.is_link then
      result[path] = { kind = "link", link = assert(P.readlink(path)) }
      count = count + 1
    elseif info.is_dir then
      if bit.band(info.mode, tonumber("700", 8)) ~= tonumber("700", 8) then
        error("Settings directory needs owner read/write/search permissions")
      end
      result[path] = { kind = "directory", mode = info.perm }
      count = count + 1
      for _, child in ipairs(P.listdir(path) or {}) do
        visit(path .. "/" .. child, excluded_set)
      end
    elseif info.is_file then
      local data = M.read(path, M.MAX_FILE)
      total = total + #data
      if total > M.MAX_TOTAL then error("Settings byte limit exceeded") end
      local key = M.digest(data)
      local blob = blobs .. "/" .. key
      if not P.exists(blob) then
        M.publish(blob, data, tonumber("600", 8))
      elseif M.digest(M.read(blob, M.MAX_FILE)) ~= key then
        error("Recovery blob was modified")
      end
      result[path] = { kind = "file", blob = key, mode = info.perm }
      count = count + 1
    else
      error("Unsupported settings object: " .. path)
    end
  end
  for _, entry in ipairs(entries) do
    local ex_set = {}
    for _, ex in ipairs(entry.exclude or {}) do ex_set[ex] = true end
    visit(entry.path, ex_set)
  end
  return result
end

function M.validate_files(files, entries, blobs)
  if type(files) ~= "table" then error("Invalid recovery file inventory") end
  local count = 0
  for _ in pairs(files) do count = count + 1 end
  if count > M.MAX_ENTRIES then error("Invalid recovery file inventory") end
  for _, entry in ipairs(entries) do
    if files[entry.path] == nil then error("Missing selected recovery root") end
  end
  local total = 0
  for name, value in pairs(files) do
    local allowed = {}
    for _, entry in ipairs(entries) do
      if name == entry.path or is_relative_to(name, entry.path) then
        allowed[#allowed + 1] = entry
      end
    end
    if #allowed ~= 1 or name:sub(1, 1) ~= "/" or has_dotdot(name) then
      error("Unlisted recovery destination")
    end
    for _, ex in ipairs(allowed[1].exclude or {}) do
      if name == ex or is_relative_to(name, ex) then
        error("Recovery record includes excluded journal")
      end
    end
    if name ~= allowed[1].path then
      local parent_rec = files[P.dirname(name)]
      if not parent_rec or parent_rec.kind ~= "directory" then
        error("Recovery parent is not a recorded directory")
      end
    end
    local kind = value.kind
    if kind == "file" or kind == "directory" then
      local mode = value.mode
      if type(mode) ~= "number" or math.floor(mode) ~= mode or mode < 0 or mode > tonumber("777", 8) then
        error("Invalid recovery permission mode")
      end
    end
    if kind == "file" then
      local key = value.blob or ""
      if type(key) ~= "string" or #key ~= 64 or not key:match("^[0-9a-f]+$") then
        error("Invalid recovery blob")
      end
      local data = M.read(blobs .. "/" .. key, M.MAX_FILE)
      if M.digest(data) ~= key then error("Recovery blob digest mismatch") end
      total = total + #data
    elseif kind == "link" then
      if type(value.link) ~= "string" or value.link:find("%z") then
        error("Invalid recovery link")
      end
    elseif kind ~= "directory" and kind ~= "absent" then
      error("Invalid recovery kind")
    end
  end
  if total > M.MAX_TOTAL then error("Recovery bytes exceed limit") end
end

function M.preserve(locations, directory)
  local manifest, entries = M.selections(locations)
  M.parents(directory)
  if P.exists(directory) or P.is_link(directory) then
    error("Checkpoint directory already exists: " .. directory)
  end
  assert(P.makedirs(directory, tonumber("700", 8)))
  ffi.C.chmod(directory, tonumber("700", 8))
  M.trusted(directory, true)
  local roots = {}
  for k, v in pairs(locations) do roots[k] = tostring(v) end
  local doc = {
    schema = 1,
    kind = "settings-checkpoint",
    status = "collecting",
    manifestSHA256 = M.digest(manifest_bytes()),
    roots = roots,
    entries = json.array(entries),
    scope = manifest.scope,
    externalOwners = json.array(manifest.externalOwners or {}),
    selection = "settings",
  }
  M.save(directory .. "/checkpoint.json", doc)
  doc.files = M.capture(entries, directory .. "/blobs")
  doc.gtk = json.null
  doc.audio = json.null
  M.validate_files(doc.files, entries, directory .. "/blobs")
  doc.status = "preserved"
  M.save(directory .. "/checkpoint.json", doc)
  return doc
end

function M.load(directory, locations)
  M.parents(directory)
  M.trusted(directory, true)
  local doc = assert(json.decode(M.read(directory .. "/checkpoint.json", M.MAX_RECORD)))
  local _, entries = M.selections(locations)
  local roots = {}
  for k, v in pairs(locations) do roots[k] = tostring(v) end
  if doc.schema ~= 1 or doc.kind ~= "settings-checkpoint"
    or doc.manifestSHA256 ~= M.digest(manifest_bytes())
    or not deep_eq(doc.roots, roots)
    or not deep_eq(doc.entries, entries)
    or (doc.selection or "settings") ~= "settings" then
    error("Checkpoint does not match selected user/manifest")
  end
  if doc.status ~= "preserved" and doc.status ~= "restoring" and doc.status ~= "restored" then
    error("Checkpoint did not complete preservation")
  end
  M.validate_files(doc.files, entries, directory .. "/blobs")
  return doc
end

function M.restore(locations, directory)
  local doc = M.load(directory, locations)
  local current = M.capture(doc.entries, directory .. "/blobs")
  local later = { schema = 1, files = current, gtk = json.null, audio = json.null }
  local later_name = M.digest(json.encode(later, { sort_keys = true })) .. ".json"
  M.save(directory .. "/new-writes/" .. later_name, later)
  doc.status = "restoring"
  M.save(directory .. "/checkpoint.json", doc)

  local original = doc.files
  local cur_names = {}
  for k in pairs(current) do cur_names[#cur_names + 1] = k end
  table.sort(cur_names, function(a, b)
    local da, db = path_depth(a), path_depth(b)
    if da ~= db then return da > db end
    return a < b
  end)

  for _, name in ipairs(cur_names) do
    local old = current[name]
    local desired = original[name] or { kind = "absent" }
    if not deep_eq(old, desired) and old.kind ~= "absent" then
      if not (old.kind == "directory" and desired.kind == "directory") then
        M.parents(name)
        local observed
        if old.kind == "directory" then
          local info = M.trusted(name)
          observed = info.is_dir and { kind = "directory", mode = info.perm } or nil
        else
          observed = M.capture({ { path = name, exclude = {} } }, directory .. "/blobs")[name]
        end
        if not deep_eq(observed, old) then
          error("Settings changed after preservation; retry to archive the newer writes")
        end
        if old.kind == "directory" then
          if ffi.C.rmdir(name) ~= 0 then error("rmdir failed: " .. P.strerror()) end
        else
          assert(P.unlink(name))
        end
        M.sync(P.dirname(name))
      end
    end
  end

  local orig_names = {}
  for k in pairs(original) do orig_names[#orig_names + 1] = k end
  table.sort(orig_names, function(a, b)
    local da, db = path_depth(a), path_depth(b)
    if da ~= db then return da < db end
    return a < b
  end)

  for _, name in ipairs(orig_names) do
    local value = original[name]
    if value.kind ~= "absent" then
      M.parents(name)
      local skip = false
      if value.kind ~= "directory" then
        local observed = M.capture({ { path = name, exclude = {} } }, directory .. "/blobs")[name]
        if deep_eq(observed, value) then
          skip = true
        elseif observed.kind ~= "absent" then
          error("A new settings writer appeared during restoration; retry to archive its writes")
        end
      end
      if not skip then
        if value.kind == "directory" then
          assert(P.makedirs(name, tonumber("700", 8)))
          ffi.C.chmod(name, value.mode)
          M.sync(P.dirname(name))
        elseif value.kind == "file" then
          M.publish(name, M.read(directory .. "/blobs/" .. value.blob, M.MAX_FILE), value.mode)
        else
          local parent = P.dirname(name)
          assert(P.makedirs(parent, tonumber("700", 8)))
          local ts = ffi.new("struct timespec")
          ffi.C.clock_gettime(0, ts)
          local tmp = parent .. "/.tamlinux-recovery-link-" .. tostring(tonumber(ts.tv_sec)) .. tostring(tonumber(ts.tv_nsec))
          local ok, err = pcall(function()
            assert(P.symlink(value.link, tmp))
            assert(P.rename(tmp, name))
            M.sync(parent)
          end)
          P.unlink(tmp)
          if not ok then error(err, 0) end
        end
      end
    end
  end

  if not deep_eq(M.capture(doc.entries, directory .. "/blobs"), original) then
    error("Settings changed during restoration; originals and later writes remain saved")
  end
  doc.status = "restored"
  M.save(directory .. "/checkpoint.json", doc)
  return doc
end

return M
