#!/usr/bin/lua5.5
-- Apply or reverse the reviewed 0.4.4g SDDM PAM hook cleanup.
--
-- The tool is deliberately narrow: it knows the two SDDM files and exact
-- pre-cleanup hashes from the reviewed 0.4.4g baseline. It never edits either
-- file until both inputs have passed validation and the checkpoint is durable.
-- Use only from the retained recovery console with SDDM stopped.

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
  ffi.cdef[[ char *realpath(const char *path, char *resolved_path); void free(void *ptr); ]]
  local r = src and ffi.C.realpath(src, nil) or nil
  local resolved = r ~= nil and ffi.string(r) or (src or "")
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
local sha256 = require("tam.sha256")

ffi.cdef[[
  unsigned int geteuid(void);
  int open(const char *pathname, int flags, ...);
  int close(int fd);
  int fsync(int fd);
  int chown(const char *pathname, unsigned int owner, unsigned int group);
  int chmod(const char *pathname, unsigned int mode);
  long write(int fd, const void *buf, unsigned long count);
  int mkstemp(char *tmpl);
]]

local O_RDONLY = 0
local O_WRONLY = 1
local O_CREAT = 0x40
local O_EXCL = 0x80
local O_DIRECTORY = P.O_DIRECTORY

local BASELINE_ORDER = { "etc/pam.d/sddm", "etc/pam.d/sddm-autologin" }
local BASELINE = {
  ["etc/pam.d/sddm"] = {
    sha256 = "b9539d9c6e9449595f4473c2541b60a83e3a836263128061bceecb738a7f4859",
    hooks = 1,
  },
  ["etc/pam.d/sddm-autologin"] = {
    sha256 = "53a935ef3d4dcc107728ff8d7109fac35b41c743cea19200d3dd498ca1748a0c",
    hooks = 2,
  },
}
local SCHEMA = 1

local M = {
  BASELINE = BASELINE,
  SCHEMA = SCHEMA,
}

local function is_hook_line(line)
  local stripped = line:gsub("\r?\n$", "")
  return stripped:match("^[ \t]*%-?auth[ \t]+optional[ \t]+pam_gnome_keyring%.so[ \t]*$") ~= nil
    or stripped:match("^[ \t]*%-?auth[ \t]+optional[ \t]+pam_gnome_keyring%.so[ \t]+auto_start[ \t]*$") ~= nil
    or stripped:match("^[ \t]*%-?session[ \t]+optional[ \t]+pam_gnome_keyring%.so[ \t]*$") ~= nil
    or stripped:match("^[ \t]*%-?session[ \t]+optional[ \t]+pam_gnome_keyring%.so[ \t]+auto_start[ \t]*$") ~= nil
end

local function split_lines_keepends(data)
  local lines = {}
  local pos = 1
  local len = #data
  while pos <= len do
    local nl = data:find("\n", pos, true)
    if nl then
      lines[#lines + 1] = data:sub(pos, nl)
      pos = nl + 1
    else
      lines[#lines + 1] = data:sub(pos)
      break
    end
  end
  return lines
end

function M.digest(data) return sha256.hex(data) end

local function target(root, rel) return root .. "/" .. rel end

local function read_regular(path)
  local info = P.lstat(path)
  if not info or not info.is_file then
    error("refusing non-regular PAM input: " .. path)
  end
  return assert(P.read_file(path)), info
end

function M.transform(data, expected, name)
  local lines = split_lines_keepends(data)
  local matches = 0
  local kept = {}
  for _, line in ipairs(lines) do
    if is_hook_line(line) then
      matches = matches + 1
    else
      kept[#kept + 1] = line
    end
  end
  if matches ~= expected then
    error(string.format("%s: expected %d GNOME keyring hooks, found %d", name, expected, matches))
  end
  local cleaned = table.concat(kept)
  if cleaned == data then
    error(name .. ": cleanup made no change")
  end
  return cleaned
end

local function sync_directory(directory)
  local fd = ffi.C.open(directory, bit.bor(O_RDONLY, O_DIRECTORY))
  if fd >= 0 then
    ffi.C.fsync(fd)
    ffi.C.close(fd)
  end
end

local function write_all(fd, data)
  local off = 0
  local ptr = ffi.cast("const char*", data)
  while off < #data do
    local n = tonumber(ffi.C.write(fd, ptr + off, #data - off))
    if n <= 0 then error("write failed") end
    off = off + n
  end
end

function M.write_atomic(path, data, mode, uid, gid)
  local parent = P.dirname(path)
  local tmpl = parent .. "/." .. P.basename(path) .. ".XXXXXX"
  local buf = ffi.new("char[?]", #tmpl + 1)
  ffi.copy(buf, tmpl)
  local fd = ffi.C.mkstemp(buf)
  if fd < 0 then error("mkstemp failed: " .. P.strerror()) end
  local temporary = ffi.string(buf)
  local ok, err = pcall(function()
    write_all(fd, data)
    ffi.C.fsync(fd)
    ffi.C.close(fd)
    fd = -1
    if ffi.C.chown(temporary, uid, gid) ~= 0 then
      error("chown failed: " .. P.strerror())
    end
    ffi.C.chmod(temporary, mode)
    assert(P.rename(temporary, path))
    sync_directory(parent)
  end)
  if fd >= 0 then ffi.C.close(fd) end
  P.unlink(temporary)
  if not ok then error(err, 0) end
end

local function save_file(directory, rel, data, info)
  local name = P.basename(rel)
  local backup = directory .. "/" .. name .. ".bytes"
  local fd = ffi.C.open(backup, bit.bor(O_WRONLY, O_CREAT, O_EXCL), ffi.cast("unsigned int", tonumber("600", 8)))
  if fd < 0 then error("cannot create backup file: " .. P.strerror()) end
  local ok, err = pcall(function()
    write_all(fd, data)
    ffi.C.fsync(fd)
  end)
  ffi.C.close(fd)
  if not ok then error(err, 0) end
  return {
    path = "/" .. rel,
    backup = name .. ".bytes",
    sha256 = sha256.hex(data),
    mode = info.perm,
    uid = info.uid,
    gid = info.gid,
  }
end

function M.write_record(directory, record)
  local tmpl = directory .. "/.transaction.XXXXXX"
  local buf = ffi.new("char[?]", #tmpl + 1)
  ffi.copy(buf, tmpl)
  local fd = ffi.C.mkstemp(buf)
  if fd < 0 then error("mkstemp failed: " .. P.strerror()) end
  local temporary = ffi.string(buf)
  local ok, err = pcall(function()
    write_all(fd, json.encode(record, { indent = 2 }) .. "\n")
    ffi.C.fsync(fd)
    ffi.C.close(fd)
    fd = -1
    ffi.C.chmod(temporary, tonumber("600", 8))
    assert(P.rename(temporary, directory .. "/transaction.json"))
    sync_directory(directory)
  end)
  if fd >= 0 then ffi.C.close(fd) end
  P.unlink(temporary)
  if not ok then error(err, 0) end
end

function M.run_systemctl()
  return P.run({ "/usr/bin/systemctl", "show", "--property=ActiveState", "--value", "sddm" })
end

function M.require_stopped_sddm()
  local r = M.run_systemctl()
  local state = (r and r.stdout or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if not r or r.code ~= 0 or state ~= "inactive" then
    error(string.format("SDDM must be verified inactive before editing PAM (state=%s)", state ~= "" and state or "unknown"))
  end
end

local function load_record(checkpoint)
  local info = P.lstat(checkpoint)
  if not info or not info.is_dir then
    error("checkpoint must be a real directory")
  end
  local record = assert(json.decode(assert(P.read_file(checkpoint .. "/transaction.json"))))
  if type(record) ~= "table" or record.schema ~= SCHEMA or record.candidate ~= "0.4.4-g"
    or type(record.files) ~= "table" then
    error("checkpoint schema or file set is invalid")
  end
  local count = 0
  for k in pairs(record.files) do
    if not BASELINE[k] then error("checkpoint schema or file set is invalid") end
    count = count + 1
  end
  if count ~= 2 then error("checkpoint schema or file set is invalid") end
  for _, rel in ipairs(BASELINE_ORDER) do
    local expected = BASELINE[rel]
    local entry = record.files[rel]
    if type(entry) ~= "table"
      or entry.path ~= "/" .. rel
      or entry.backup ~= P.basename(rel) .. ".bytes"
      or entry.sha256 ~= expected.sha256
      or type(entry.afterSha256) ~= "string"
      or #entry.afterSha256 ~= 64
      or not entry.afterSha256:match("^[0-9a-f]+$") then
      error("checkpoint metadata is invalid for " .. rel)
    end
  end
  return record
end

local function resolve_root(root)
  local r = ffi.C.realpath(root, nil)
  if r ~= nil then
    local s = ffi.string(r)
    ffi.C.free(r)
    return s
  end
  return root
end

function M.apply(root, checkpoint)
  if resolve_root(root) == "/" then
    if tonumber(ffi.C.geteuid()) ~= 0 then
      error("apply must run as root from the verified recovery console")
    end
    M.require_stopped_sddm()
  end
  local record
  if P.is_link(checkpoint) or P.exists(checkpoint) then
    record = load_record(checkpoint)
    if record.state ~= "prepared" and record.state ~= "partial" and record.state ~= "applied" then
      error("checkpoint is not an applicable 0.4.4g transaction")
    end
  else
    local prepared = {}
    for _, rel in ipairs(BASELINE_ORDER) do
      local expected = BASELINE[rel]
      local data, info = read_regular(target(root, rel))
      if sha256.hex(data) ~= expected.sha256 then
        error(rel .. ": baseline hash drift; no files changed")
      end
      local after = M.transform(data, expected.hooks, rel)
      prepared[rel] = { data = data, info = info, after = after }
    end
    assert(P.makedirs(P.dirname(checkpoint), tonumber("700", 8)))
    local temporary = assert(P.mkdtemp("." .. P.basename(checkpoint) .. ".", P.dirname(checkpoint)))
    ffi.C.chmod(temporary, tonumber("700", 8))
    local ok, err = pcall(function()
      local files = {}
      for _, rel in ipairs(BASELINE_ORDER) do
        local item = prepared[rel]
        local entry = save_file(temporary, rel, item.data, item.info)
        entry.afterSha256 = sha256.hex(item.after)
        files[rel] = entry
      end
      record = { schema = SCHEMA, candidate = "0.4.4-g", state = "prepared", files = files }
      M.write_record(temporary, record)
      sync_directory(temporary)
      assert(P.rename(temporary, checkpoint))
      sync_directory(P.dirname(checkpoint))
    end)
    if not ok then
      P.rmtree(temporary)
      error(err, 0)
    end
  end

  local plans = {}
  for _, rel in ipairs(BASELINE_ORDER) do
    local original = BASELINE[rel]
    local path = target(root, rel)
    local current, info = read_regular(path)
    local entry = record.files[rel]
    local current_hash = sha256.hex(current)
    if current_hash ~= entry.afterSha256 then
      if current_hash ~= entry.sha256 then
        error(rel .. ": drift since checkpoint; no additional files changed")
      end
      local after = M.transform(current, original.hooks, rel)
      if sha256.hex(after) ~= entry.afterSha256 then
        error(rel .. ": derived output differs from checkpoint")
      end
      plans[#plans + 1] = { rel = rel, path = path, after = after, info = info }
    end
  end
  for _, item in ipairs(plans) do
    M.write_atomic(item.path, item.after, item.info.perm, item.info.uid, item.info.gid)
    record.state = "partial"
    M.write_record(checkpoint, record)
  end
  record.state = "applied"
  M.write_record(checkpoint, record)
end

function M.restore(root, checkpoint, preserve)
  if resolve_root(root) == "/" then
    if tonumber(ffi.C.geteuid()) ~= 0 then
      error("restore must run as root from the verified recovery console")
    end
    M.require_stopped_sddm()
  end
  local record = load_record(checkpoint)
  if P.is_link(preserve) or not P.exists(preserve) then
    local current_files = {}
    for _, rel in ipairs(BASELINE_ORDER) do
      local data, info = read_regular(target(root, rel))
      current_files[rel] = { data = data, info = info }
    end
    assert(P.makedirs(P.dirname(preserve), tonumber("700", 8)))
    local temporary = assert(P.mkdtemp("." .. P.basename(preserve) .. ".", P.dirname(preserve)))
    ffi.C.chmod(temporary, tonumber("700", 8))
    local ok, err = pcall(function()
      local preserved = {}
      for _, rel in ipairs(BASELINE_ORDER) do
        local item = current_files[rel]
        preserved[rel] = save_file(temporary, rel, item.data, item.info)
      end
      local tmpl = temporary .. "/.preserved.XXXXXX"
      local buf = ffi.new("char[?]", #tmpl + 1)
      ffi.copy(buf, tmpl)
      local fd = ffi.C.mkstemp(buf)
      if fd < 0 then error("mkstemp failed") end
      local rec_path = ffi.string(buf)
      write_all(fd, json.encode({ schema = SCHEMA, files = preserved }, { indent = 2 }) .. "\n")
      ffi.C.fsync(fd)
      ffi.C.close(fd)
      ffi.C.chmod(rec_path, tonumber("600", 8))
      assert(P.rename(rec_path, temporary .. "/preserved.json"))
      sync_directory(temporary)
      assert(P.rename(temporary, preserve))
      sync_directory(P.dirname(preserve))
    end)
    if not ok then
      P.rmtree(temporary)
      error(err, 0)
    end
  else
    local pinfo = P.lstat(preserve)
    if not pinfo or not pinfo.is_dir then
      error("preserve target must be a real directory")
    end
    local preserved = assert(json.decode(assert(P.read_file(preserve .. "/preserved.json"))))
    if type(preserved) ~= "table" or preserved.schema ~= SCHEMA or type(preserved.files) ~= "table" then
      error("preserve directory is incomplete or belongs to another transaction")
    end
    local count = 0
    for k in pairs(preserved.files) do
      if not BASELINE[k] then error("preserve directory is incomplete or belongs to another transaction") end
      count = count + 1
    end
    if count ~= 2 then error("preserve directory is incomplete or belongs to another transaction") end
    for _, rel in ipairs(BASELINE_ORDER) do
      local entry = preserved.files[rel]
      local data = assert(P.read_file(preserve .. "/" .. entry.backup))
      if sha256.hex(data) ~= entry.sha256 then
        error("preserved current-state hash mismatch for " .. rel)
      end
    end
  end

  local restore_plans = {}
  for _, rel in ipairs(BASELINE_ORDER) do
    local entry = record.files[rel]
    local data = assert(P.read_file(checkpoint .. "/" .. entry.backup))
    if sha256.hex(data) ~= entry.sha256 then
      error("checkpoint backup hash mismatch for " .. rel)
    end
    local current = read_regular(target(root, rel))
    if sha256.hex(current) ~= entry.sha256 then
      restore_plans[#restore_plans + 1] = { rel = rel, data = data, entry = entry }
    end
  end
  for _, item in ipairs(restore_plans) do
    M.write_atomic(target(root, item.rel), item.data, item.entry.mode, item.entry.uid, item.entry.gid)
  end
  record.state = "restored"
  M.write_record(checkpoint, record)
end

function M.verify(root, checkpoint)
  local record = load_record(checkpoint)
  for _, rel in ipairs(BASELINE_ORDER) do
    local entry = record.files[rel]
    local data, info = read_regular(target(root, rel))
    local value = sha256.hex(data)
    local state = (value == entry.sha256) and "before" or ((value == entry.afterSha256) and "after" or "drift")
    io.stdout:write(string.format("%s %s sha256=%s mode=%04o uid=%d gid=%d\n",
      entry.path, state, value, info.perm, info.uid, info.gid))
    if state == "drift" then
      error(rel .. ": current bytes match neither recorded state")
    end
  end
end

local function main(argv)
  local root = "/"
  local command, checkpoint, preserve
  local i = 1
  while i <= #argv do
    local a = argv[i]
    if a == "--root" then i = i + 1; root = argv[i]
    elseif a == "--checkpoint" then i = i + 1; checkpoint = argv[i]
    elseif a == "--preserve-current" then i = i + 1; preserve = argv[i]
    elseif a == "apply" or a == "restore" or a == "verify" then command = a
    elseif a == "-h" or a == "--help" then
      io.stdout:write("usage: pam-transaction.lua {apply,restore,verify} --checkpoint DIR [--preserve-current DIR]\n")
      return 0
    else
      io.stderr:write("pam-transaction: unknown argument: " .. tostring(a) .. "\n")
      return 2
    end
    i = i + 1
  end
  if not command or not checkpoint or (command == "restore" and not preserve) then
    io.stderr:write("pam-transaction: missing required arguments\n")
    return 2
  end
  local ok, err = pcall(function()
    if command == "apply" then M.apply(root, checkpoint)
    elseif command == "restore" then M.restore(root, checkpoint, preserve)
    else M.verify(root, checkpoint) end
  end)
  if not ok then
    local msg = tostring(err):gsub("^[^:]+:%d+:%s*", "")
    io.stderr:write("pam-transaction: " .. msg .. "\n")
    return 1
  end
  return 0
end

if (... == "__tam_pam_transaction_module__") then
  return M
end

os.exit(main(arg))
