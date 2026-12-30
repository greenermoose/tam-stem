--- Native DNS recovery with real files and a bounded daemon fixture.
local H = require("harness")

local ROOT = H.ROOT
local SOURCE = ROOT .. "/src/commands/tam-dns/dns_recovery.lua"
local R = assert(loadfile(SOURCE))()

local T = H.suite("test_dns_recovery")

local CONNECTION = "11111111-2222-3333-4444-555555555555"
local LATER_CONNECTION = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
local UNITS = R.UNITS

local function deepcopy(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, val in pairs(v) do out[k] = deepcopy(val) end
  return out
end

local function make_daemon(state)
  local d = { state = deepcopy(state) }
  function d:profiles() return deepcopy(self.state.connections) end
  function d:profile(uuid) return deepcopy(self.state.connections[uuid]) end
  function d:units() return deepcopy(self.state.services) end
  function d:modify(uuid, fields)
    if self.state.fail_modify then
      error({ kind = "CalledProcessError", message = "nmcli connection modify failed" }, 0)
    end
    self.state.connections[uuid].fields = deepcopy(fields)
  end
  function d:reload(units)
    self.state.services = deepcopy(units)
  end
  return d
end

local function uid()
  local r = H.run({ "id", "-u" })
  return tonumber((r.out:gsub("%s+$", "")))
end

local function profile(dns)
  return { type = "802-3-ethernet",
    fields = { ["ipv4.ignore-auto-dns"] = dns ~= "" and "yes" or "no",
      ["ipv4.dns"] = dns or "",
      ["ipv6.ignore-auto-dns"] = "no", ["ipv6.dns"] = "" } }
end

local function new_daemon()
  return make_daemon({
    connections = { [CONNECTION] = profile("") },
    services = { [UNITS[1]] = "active", [UNITS[2]] = "inactive" },
  })
end

local S
local function setup()
  local tmp = H.tmpdir("dns-recovery")
  S = { root = tmp, base = tmp .. "/private-recovery",
    files = { tmp .. "/etc/NetworkManager/dns.conf",
      tmp .. "/etc/systemd/resolved.conf" },
    daemon = new_daemon() }
  H.mkdirp(tmp .. "/etc/NetworkManager")
  H.write(S.files[1], "original DNS config\n")
  H.chmod("640", S.files[1])
  H.mkdirp(tmp .. "/etc/systemd")
end

local function preserve()
  return R.preserve(S.base, S.files, S.daemon, uid())
end

local function restore_pcall(journal)
  local ok, res = pcall(R.restore, journal, S.base, S.files, S.daemon, uid())
  if ok then return { ok = true, result = res } end
  local kind = type(res) == "table" and res.kind or "ValueError"
  local msg = type(res) == "table" and res.message or tostring(res)
  return { ok = false, error = kind, message = msg }
end

local function later()
  H.write(S.files[1], "later DNS config\n")
  H.chmod("600", S.files[1])
  H.write(S.files[2], "later resolved config\n")
  S.daemon.state.connections[CONNECTION] = profile("8.8.8.8")
  S.daemon.state.connections[LATER_CONNECTION] = profile("192.0.2.1")
  S.daemon.state.services[UNITS[2]] = "active"
end

T("original bytes modes absence profile fields and units restore", function()
  setup()
  local journal = preserve()
  later()
  local r = restore_pcall(journal)
  H.eq(r.ok, true, r.message)
  H.eq(r.result.status, "restored")
  H.eq(H.read(S.files[1]), "original DNS config\n")
  H.eq(H.stat_mode(S.files[1]), "640")
  H.ok(not H.exists(S.files[2]))
  H.eq(S.daemon.state.connections[CONNECTION], profile(""))
  H.eq(S.daemon.state.connections[LATER_CONNECTION], profile("192.0.2.1"))
  H.eq(S.daemon.state.services[UNITS[2]], "inactive")
  local laters = H.find(journal, "later-*.json")
  H.ok(#laters >= 1)
  local archived = H.json_decode(H.read(laters[1])).state
  H.eq(archived.profiles[CONNECTION], profile("8.8.8.8"))
  H.eq(archived.units[UNITS[2]], "active")
  H.eq(H.b64decode(archived.files[S.files[1]].bytes), "later DNS config\n")
  local r2 = restore_pcall(journal)
  H.eq(r2.ok, true, r2.message)
end)

T("interrupted restore retries and keeps additional later writes", function()
  setup()
  local journal = preserve()
  later()
  S.daemon.state.fail_modify = true
  local r = restore_pcall(journal)
  H.eq(r.ok, false)
  H.eq(r.error, "CalledProcessError")
  H.eq(H.json_decode(H.read(journal .. "/restore.json")).status, "restoring")
  H.write(S.files[1], "new write after interruption")
  S.daemon.state.fail_modify = false
  local r2 = restore_pcall(journal)
  H.eq(r2.ok, true, r2.message)
  local archives = {}
  for _, p in ipairs(H.find(journal, "later-*.json")) do
    archives[#archives + 1] = H.json_decode(H.read(p))
  end
  H.greater_eq(#archives, 2)
  local found = false
  for _, a in ipairs(archives) do
    if H.b64decode(a.state.files[S.files[1]].bytes) == "new write after interruption" then
      found = true
    end
  end
  H.ok(found)
end)

T("corrupt original or unlisted destination blocks all native writes", function()
  setup()
  local journal = preserve()
  later()
  for _, kind in ipairs({ "bytes", "destination" }) do
    local doc = H.json_decode(H.read(journal .. "/checkpoint.json"))
    if kind == "bytes" then
      doc.before.files[S.files[1]].bytes = "Y29ycnVwdA=="
    else
      doc.before.files[S.root .. "/unrelated"] = { present = false }
    end
    doc.beforeSha256 = R.digest(R.encoded(doc.before))
    R.save(journal .. "/checkpoint.json", doc)
    local r = restore_pcall(journal)
    H.eq(r.ok, false, kind)
    H.eq(r.error, "ValueError", kind)
    H.eq(H.read(S.files[1]), "later DNS config\n", kind)
    H.eq(S.daemon.state.connections[CONNECTION], profile("8.8.8.8"), kind)
  end
end)

T("missing original connection blocks before file changes", function()
  setup()
  local journal = preserve()
  later()
  S.daemon.state.connections[CONNECTION] = nil
  local r = restore_pcall(journal)
  H.eq(r.ok, false)
  H.eq(r.error, "ValueError")
  H.eq(H.read(S.files[1]), "later DNS config\n")
  H.ok(not H.exists(journal .. "/restore.json"))
end)

T("corrupt existing later archive blocks overwrite", function()
  setup()
  local journal = preserve()
  later()
  local current = R.observe(S.files, S.daemon, uid())
  local d = R.digest(R.encoded(current))
  R.save(journal .. "/later-" .. d .. ".json", { schema = 1, state = "corrupt" })
  local r = restore_pcall(journal)
  H.eq(r.ok, false)
  H.eq(r.error, "ValueError")
  H.eq(H.read(S.files[1]), "later DNS config\n")
end)

T("links and redirected native parents are refused", function()
  setup()
  local outside = S.root .. "/outside"
  H.write(outside, "keep")
  os.remove(S.files[1])
  H.symlink(outside, S.files[1])
  local ok = pcall(R.preserve, S.base, S.files, S.daemon, uid())
  H.eq(ok, false)
  H.eq(H.read(outside), "keep")
end)

T("concurrent writer after archival is preserved on retry", function()
  setup()
  local journal = preserve()
  later()
  local real_save = R.save
  R.save = function(path, value)
    real_save(path, value)
    if path == journal .. "/restore.json" then
      H.write(S.files[1], "concurrent latest values")
    end
  end
  local r = restore_pcall(journal)
  R.save = real_save
  H.eq(r.ok, false)
  H.eq(r.error, "ValueError")
  H.match(r.message, "changed after archival")
  H.eq(H.read(S.files[1]), "concurrent latest values")
  local r2 = restore_pcall(journal)
  H.eq(r2.ok, true, r2.message)
  H.eq(H.read(S.files[1]), "original DNS config\n")
end)

T("without systemd NetworkManager answers and systemctl is never called", function()
  local real = R.systemd_booted
  R.systemd_booted = function() return false end
  local running, tools = "running\n", {}
  local p = R.new_provider()
  function p:run(tool)
    tools[#tools + 1] = tool
    return { code = 0, stdout = running, stderr = "" }
  end
  local ok, err = pcall(function()
    H.eq(p:units(), { [UNITS[1]] = "active", [UNITS[2]] = "inactive" })
    running = "not running\n"
    H.eq(p:units(), { [UNITS[1]] = "inactive", [UNITS[2]] = "inactive" })
    p:reload({ [UNITS[1]] = "inactive", [UNITS[2]] = "inactive" })
  end)
  R.systemd_booted = real
  H.ok(ok, tostring(err))
  for _, tool in ipairs(tools) do H.eq(tool, "nmcli") end
end)

T("non root cli cannot enable fixture overrides or mutate native state", function()
  if uid() == 0 then H.skip("Requires an unprivileged caller") end
  setup()
  local r = H.run({ "lua5.5", "-E", SOURCE, "preserve" }, {
    env = H.full_env({ TAMLINUX_NETWORK_RECOVERY = S.base }), timeout = 30 })
  H.ne(r.code, 0)
  H.contains(r.err, "root authorization")
  H.ok(not H.exists(S.base))
end)
