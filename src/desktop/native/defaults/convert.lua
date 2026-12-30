#!/usr/bin/lua5.5
-- Explicit, checkpointed native defaults. Never run from a package hook.
--
-- The CLI uses fixed host paths and requires root. Stop configuration writers
-- before apply/restore; reload services separately after inspecting the result.
-- plan is read-only. A checkpoint label is single-use, including after rollback.

do
  local src = debug.getinfo(1, "S").source:match("^@(.*)$") or ""
  local home = os.getenv("HOME") or ""
  if src:find("/src/desktop/native/defaults/", 1, true) and home ~= "" then
    package.cpath = home .. "/.local/lib/lua/5.5/?.so;/usr/lib/lua/5.5/?.so"
  else
    package.cpath = "/usr/lib/lua/5.5/?.so"
  end
end

local bit = require("bit")
local ffi = require("ffi")

local HERE
do
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  ffi.cdef[[ char *realpath(const char *path, char *resolved_path); void free(void *ptr); ]]
  local r = src and ffi.C.realpath(src, nil) or nil
  local resolved = r ~= nil and ffi.string(r) or (src or "")
  if r ~= nil then ffi.C.free(r) end
  HERE = resolved:match("^(.*)/[^/]+$") or "."
  if HERE:sub(-24) == "/desktop/native/defaults" then
    package.path = HERE .. "/?.lua;" .. HERE .. "/../../../../../libtam/lua/?.lua;/usr/share/tamlinux/lua/?.lua"
  else
    package.path = HERE .. "/?.lua;" .. HERE .. "/../../lua/?.lua;/usr/share/tamlinux/lua/?.lua"
  end
end

local json = require("tam.json")
local P = require("tam.posix")
local rec = require("native_recovery")

pcall(ffi.cdef, "struct timespec { long tv_sec; long tv_nsec; };")
ffi.cdef[[
  unsigned int getuid(void);
  unsigned int getgid(void);
  int chown(const char *pathname, unsigned int owner, unsigned int group);
  int open(const char *pathname, int flags, ...);
  int close(int fd);
  int flock(int fd, int operation);
  int clock_gettime(int clk_id, struct timespec *tp);
]]

local HOSTS = "mymachines mdns_minimal [NOTFOUND=return] resolve files myhostname dns"
local ARCH_HOSTS = {
  "mymachines resolve [!UNAVAIL=return] files myhostname dns",
  "mymachines resolve [!UNAVAIL=return] files myhostname dns myhostname",
  "files mymachines myhostname resolve [!UNAVAIL=return] dns",
}
local DOCKER = {
  ["log-driver"] = "json-file",
  ["log-opts"] = { ["max-size"] = "10m", ["max-file"] = "5" },
  dns = json.array({ "172.17.0.1" }),
  bip = "172.17.0.1/16",
}
local PAIRED_ORDER = {
  "sudoers.d/70-tamlinux-passwd-tries",
  "systemd/resolved.conf.d/10-tamlinux-multicast.conf",
  "systemd/resolved.conf.d/20-tamlinux-docker-dns.conf",
}
local PAIRED = {
  ["sudoers.d/70-tamlinux-passwd-tries"] = { "Defaults passwd_tries=10\n", tonumber("440", 8) },
  ["systemd/resolved.conf.d/10-tamlinux-multicast.conf"] = { "[Resolve]\nLLMNR=no\nMulticastDNS=no\n", tonumber("644", 8) },
  ["systemd/resolved.conf.d/20-tamlinux-docker-dns.conf"] = { "[Resolve]\nDNSStubListenerExtra=172.17.0.1\n", tonumber("644", 8) },
}
local PATHS = {
  "security/faillock.conf", "nsswitch.conf", "cups/cups-files.conf", "docker/daemon.json",
  "sudoers.d/70-tamlinux-passwd-tries",
  "systemd/resolved.conf.d/10-tamlinux-multicast.conf",
  "systemd/resolved.conf.d/20-tamlinux-docker-dns.conf",
}

local manifest_paths = json.array({})
for _, p in ipairs(PATHS) do
  manifest_paths[#manifest_paths + 1] = { root = "config", path = p, exclude = json.array({}) }
end
local MANIFEST = {
  schema = 1,
  scope = "Native authentication, NSS, CUPS and Docker paired defaults",
  paths = manifest_paths,
  applicationRoots = {},
  gtkKeys = json.array({}),
  externalOwners = json.array({ "Services, packages, boot and user settings are separate transactions." }),
}

rec.MANIFEST = {
  read_bytes = function() return json.encode(MANIFEST, { sort_keys = true }) end,
}

local M = {
  HOSTS = HOSTS,
  ARCH_HOSTS = ARCH_HOSTS,
  DOCKER = DOCKER,
  PAIRED = PAIRED,
  PATHS = PATHS,
}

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

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function etc_path(root, rel)
  local r = root:gsub("/+$", "")
  return (r == "" and "/etc/" or (r .. "/etc/")) .. rel
end

function M.inspect(path)
  rec.parents(path)
  local cur = P.dirname(path)
  while cur ~= "/" and cur ~= "." do
    if P.basename(cur) == "etc" then break end
    if P.exists(cur) then
      local info = rec.trusted(cur)
      if not info.is_dir or bit.band(info.mode, tonumber("022", 8)) ~= 0 then
        error("Untrusted native config parent: " .. cur)
      end
    end
    local nxt = P.dirname(cur)
    if nxt == cur then break end
    cur = nxt
  end
  if not P.exists(path) and not P.is_link(path) then
    return { kind = "absent" }
  end
  local info = rec.trusted(path)
  if not info.is_file or bit.band(info.mode, tonumber("022", 8)) ~= 0 then
    error("Expected an owned, non-writable regular config: " .. path)
  end
  local data = rec.read(path, 1024 * 1024)
  return {
    kind = "file",
    sha256 = rec.digest(data),
    mode = info.perm,
    uid = info.uid,
    gid = info.gid,
  }
end

local function escape_pat(s)
  return (s:gsub("([%^%$%(%)%%%.%[%]%*%+%-%?])", "%%%1"))
end

function M.setting(text, key, value, accepted, separator)
  separator = separator or " = "
  local accepted_set = { [value] = true }
  for _, a in ipairs(accepted) do accepted_set[a] = true end
  local key_pat = "^%s*" .. escape_pat(key) .. "(.*)$"

  local lines = {}
  local pos = 1
  local len = #text
  while pos <= len do
    local nl = text:find("\n", pos, true)
    if nl then
      lines[#lines + 1] = { body = text:sub(pos, nl - 1), eol = "\n" }
      pos = nl + 1
    else
      lines[#lines + 1] = { body = text:sub(pos), eol = "" }
      break
    end
  end

  local match_idx = {}
  local match_vals = {}
  for idx, entry in ipairs(lines) do
    local rest = entry.body:match(key_pat)
    if rest then
      local val_raw = rest:match("^%s*=%s*(.*)$") or rest:match("^%s+(.*)$")
      if val_raw then
        val_raw = val_raw:gsub("#.*$", "")
        val_raw = trim(val_raw)
        if val_raw ~= "" then
          match_idx[#match_idx + 1] = idx
          match_vals[#match_vals + 1] = val_raw
        end
      end
    end
  end

  if #match_idx > 1 then
    error("Administrator setting conflicts: " .. key)
  end
  if #match_idx == 1 then
    if not accepted_set[match_vals[1]] then
      error("Administrator setting conflicts: " .. key)
    end
    if match_vals[1] == value then
      return text
    end
    lines[match_idx[1]].body = key .. separator .. value
    local out = {}
    for _, entry in ipairs(lines) do out[#out + 1] = entry.body .. entry.eol end
    return table.concat(out)
  end

  local prefix = (text == "" or text:sub(-1) == "\n") and text or (text .. "\n")
  return prefix .. key .. separator .. value .. "\n"
end

function M.plan(root)
  local before = {}
  for _, p in ipairs(PATHS) do
    before[p] = M.inspect(etc_path(root, p))
  end

  local function read_text(p, required)
    if before[p].kind == "absent" then
      if required then error("Required Arch configuration missing: " .. p) end
      return ""
    end
    return rec.read(etc_path(root, p), 1024 * 1024)
  end

  local after = {}
  after["security/faillock.conf"] = M.setting(read_text("security/faillock.conf", true), "deny", "10", { "3" })

  local nss = read_text("nsswitch.conf", true)
  local host_lines = {}
  for line in (nss .. "\n"):gmatch("(.-)\n") do
    local h = line:match("^hosts:%s*(.-)%s*$")
    if h ~= nil then host_lines[#host_lines + 1] = h end
  end
  local allowed_hosts = { [HOSTS] = true }
  for _, h in ipairs(ARCH_HOSTS) do allowed_hosts[h] = true end
  local collapsed = host_lines[1] and trim(host_lines[1]:gsub("%s+", " ")) or ""
  if #host_lines ~= 1 or not allowed_hosts[collapsed] then
    error("Administrator hosts line conflicts; review NSS before conversion")
  end
  local nss_out = {}
  local pos = 1
  while pos <= #nss do
    local nl = nss:find("\n", pos, true)
    local line = nl and nss:sub(pos, nl - 1) or nss:sub(pos)
    local eol = nl and "\n" or ""
    if line:match("^hosts:") then
      nss_out[#nss_out + 1] = "hosts: " .. HOSTS .. eol
    else
      nss_out[#nss_out + 1] = line .. eol
    end
    if not nl then break end
    pos = nl + 1
  end
  after["nsswitch.conf"] = table.concat(nss_out)

  if before["cups/cups-files.conf"].kind ~= "absent" then
    local cups = read_text("cups/cups-files.conf")
    for _, spec in ipairs({
      { "User", "209", { "cups", "daemon" } },
      { "Group", "209", { "cups", "lp" } },
      { "PeerCred", "on", { "yes" } },
    }) do
      cups = M.setting(cups, spec[1], spec[2], spec[3], " ")
    end
    local has_browsed = false
    for line in (cups .. "\n"):gmatch("(.-)\n") do
      if line:match("^SystemGroup%s+cups%-browsed sys root%s*$") then
        has_browsed = true
        break
      end
    end
    if not has_browsed then
      cups = M.setting(cups, "SystemGroup", "sys root", { "sys", "root", "lpadmin", "sys root wheel" }, " ")
    end
    after["cups/cups-files.conf"] = cups
  end

  local docker_raw = read_text("docker/daemon.json")
  local docker = docker_raw ~= "" and assert(json.decode(docker_raw)) or {}
  if type(docker) ~= "table" or json.is_array(docker) then
    error("Docker config must be an object")
  end
  for k, v in pairs(DOCKER) do
    if docker[k] ~= nil and not deep_eq(docker[k], v) then
      error("Administrator Docker setting conflicts: " .. k)
    end
    docker[k] = v
  end
  after["docker/daemon.json"] = json.encode(docker, { indent = 2, sort_keys = true }) .. "\n"

  for _, p in ipairs(PAIRED_ORDER) do
    local val = PAIRED[p][1]
    if before[p].kind ~= "absent" and read_text(p) ~= val then
      error("Existing Tamlinux pair conflicts: " .. p)
    end
    after[p] = val
  end

  local changes = {}
  local skipped = json.array({})
  local uid, gid = tonumber(ffi.C.getuid()), tonumber(ffi.C.getgid())
  for _, p in ipairs(PATHS) do
    local val = after[p]
    if val ~= nil then
      local old = before[p]
      local mode = old.mode or (PAIRED[p] and PAIRED[p][2]) or tonumber("644", 8)
      local target = {
        kind = "file",
        sha256 = rec.digest(val),
        mode = mode,
        uid = old.uid or uid,
        gid = old.gid or gid,
      }
      changes[p] = { before = old, after = target, text = val }
    else
      skipped[#skipped + 1] = p
    end
  end
  return { schema = 1, root = tostring(root), changes = changes, skipped = skipped }
end

function M.apply(root, checkpoint, stop_after)
  local rroot = tostring(root):gsub("/+$", "")
  local locations = {
    config = rroot == "" and "/etc" or (rroot .. "/etc"),
    home = rroot == "" and "/root" or (rroot .. "/root"),
  }
  local journal = checkpoint .. "/conversion.json"
  if not P.exists(checkpoint) then
    local selected = M.plan(root)
    rec.preserve(locations, checkpoint)
    rec.save(journal, selected)
  end
  local saved = rec.load(checkpoint, locations)
  if not P.exists(journal) then
    if saved.status ~= "preserved" or not deep_eq(rec.capture(saved.entries, checkpoint .. "/blobs"), saved.files) then
      error("Incomplete checkpoint requires inspection")
    end
    rec.save(journal, M.plan(root))
  end
  local selected = assert(json.decode(rec.read(journal, rec.MAX_RECORD)))
  if saved.status ~= "preserved" or selected.root ~= tostring(root) then
    error("Checkpoint has been restored or belongs to another root")
  end
  for _, p in ipairs(PATHS) do
    local item = selected.changes[p]
    if item then
      local cur = M.inspect(etc_path(root, p))
      if not deep_eq(cur, item.before) and not deep_eq(cur, item.after) then
        error("Configuration changed since checkpoint: " .. p)
      end
    end
  end
  local index = 0
  for _, p in ipairs(PATHS) do
    local item = selected.changes[p]
    if item then
      index = index + 1
      local destination = etc_path(root, p)
      if not deep_eq(M.inspect(destination), item.after) then
        assert(P.makedirs(P.dirname(destination), tonumber("755", 8)))
        rec.publish(destination, item.text, item.after.mode)
        ffi.C.chown(destination, item.after.uid, item.after.gid)
        if not deep_eq(M.inspect(destination), item.after) then
          error("Installed default differs: " .. p)
        end
        if stop_after == index then
          error("InterruptedError: Injected conversion interruption")
        end
      end
    end
  end
  return selected
end

function M.restore(root, checkpoint)
  local selected = assert(json.decode(rec.read(checkpoint .. "/conversion.json", rec.MAX_RECORD)))
  if selected.root ~= tostring(root) then
    error("Checkpoint root differs")
  end
  local ts = ffi.new("struct timespec")
  ffi.C.clock_gettime(0, ts)
  local snap = {}
  for _, p in ipairs(PATHS) do snap[p] = M.inspect(etc_path(root, p)) end
  rec.save(checkpoint .. "/native-new-writes/" .. tostring(tonumber(ts.tv_sec)) .. string.format("%09d", tonumber(ts.tv_nsec)), snap)

  local rroot = tostring(root):gsub("/+$", "")
  local locations = {
    config = rroot == "" and "/etc" or (rroot .. "/etc"),
    home = rroot == "" and "/root" or (rroot .. "/root"),
  }
  local result = rec.restore(locations, checkpoint)
  for _, p in ipairs(PATHS) do
    local item = selected.changes[p]
    if item then
      if item.before.kind == "file" then
        ffi.C.chown(etc_path(root, p), item.before.uid, item.before.gid)
      end
      if not deep_eq(M.inspect(etc_path(root, p)), item.before) then
        error("Restored config identity differs: " .. p)
      end
    end
  end
  return result
end

local function main(argv)
  local action, label = argv[1], argv[2]
  if action ~= "plan" and action ~= "apply" and action ~= "restore" and action ~= "status" then
    io.stderr:write("usage: convert.lua {plan,apply,restore,status} [label]\n")
    return 2
  end
  if tonumber(ffi.C.getuid()) ~= 0 then
    io.stderr:write("Native defaults refused: Root required; this command accepts no caller-supplied file paths\n")
    return 2
  end
  if action ~= "plan" and (not label or #label > 64 or not label:match("^[a-zA-Z0-9][a-zA-Z0-9._-]*$")) then
    io.stderr:write("Native defaults refused: A bounded checkpoint label is required\n")
    return 2
  end
  local lock = ffi.C.open("/run/lock/tamlinux-native-defaults.lock", bit.bor(P.O_CREAT, P.O_RDWR, P.O_NOFOLLOW), ffi.cast("unsigned int", tonumber("600", 8)))
  if lock < 0 then
    io.stderr:write("Native defaults refused: cannot open lock\n")
    return 1
  end
  local ok, result = pcall(function()
    if ffi.C.flock(lock, 6) ~= 0 then error("lock busy") end -- LOCK_EX | LOCK_NB
    local root = "/"
    local checkpoint = "/var/lib/tamlinux/native-defaults/" .. (label or "unused")
    if action == "plan" then return M.plan(root)
    elseif action == "apply" then return M.apply(root, checkpoint)
    elseif action == "restore" then return M.restore(root, checkpoint)
    else return rec.load(checkpoint, { config = "/etc", home = "/root" }) end
  end)
  ffi.C.close(lock)
  if not ok then
    local msg = tostring(result):gsub("^[^:]+:%d+:%s*", "")
    io.stderr:write("Native defaults refused: " .. msg .. "\n")
    return 1
  end
  io.stdout:write(json.encode(result, { sort_keys = true }) .. "\n")
  return 0
end

if (... == "__tam_native_defaults_convert_module__") then
  return M
end

os.exit(main(arg))
