--- Native DNS recovery with real files and a bounded daemon fixture.
local H = require("harness")

local ROOT = H.ROOT
local SOURCE = ROOT .. "/src/commands/tam-dns/dns_recovery.py"
local DRIVER = ROOT .. "/tests/lua/dns_driver.py"

local T = H.suite("test_dns_recovery")

local CONNECTION = "11111111-2222-3333-4444-555555555555"
local LATER_CONNECTION = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"

local UNITS = nil
local function units()
  if not UNITS then
    UNITS = drive({ op = "consts" }).units
  end
  return UNITS
end

function drive(prog)
  local r = H.run({ "python3", "-I", DRIVER }, {
    env = { DNS_RECOVERY_SOURCE = SOURCE,
      PATH = os.getenv("PATH") or "/usr/bin" },
    input = H.json_encode(prog), timeout = 30 })
  H.eq(r.code, 0, r.err .. r.out)
  local emitted = nil
  for line in (r.out .. "\n"):gmatch("(.-)\n") do
    if line:sub(1, 8) == "__EMIT__" then emitted = H.json_decode(line:sub(9)) end
  end
  H.not_nil(emitted, "driver emitted nothing: " .. r.out)
  return emitted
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
  return { connections = { [CONNECTION] = profile("") },
    services = { [units()[1]] = "active", [units()[2]] = "inactive" } }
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
  local r = drive({ op = "preserve", base = S.base, files = S.files,
    daemon = S.daemon, uid = uid() })
  H.eq(r.ok, true, r.message)
  S.daemon = r.daemon
  return r.journal
end

local function restore(journal)
  local r = drive({ op = "restore", journal = journal, base = S.base,
    files = S.files, daemon = S.daemon, uid = uid() })
  S.daemon = r.daemon or S.daemon
  return r
end

local function later()
  H.write(S.files[1], "later DNS config\n")
  H.chmod("600", S.files[1])
  H.write(S.files[2], "later resolved config\n")
  S.daemon.connections[CONNECTION] = profile("8.8.8.8")
  S.daemon.connections[LATER_CONNECTION] = profile("192.0.2.1")
  S.daemon.services[units()[2]] = "active"
end

T("original bytes modes absence profile fields and units restore", function()
  setup()
  local journal = preserve()
  later()
  local r = restore(journal)
  H.eq(r.ok, true, r.message)
  H.eq(r.result.status, "restored")
  H.eq(H.read(S.files[1]), "original DNS config\n")
  H.eq(H.stat_mode(S.files[1]), "640")
  H.ok(not H.exists(S.files[2]))
  H.eq(S.daemon.connections[CONNECTION], profile(""))
  H.eq(S.daemon.connections[LATER_CONNECTION], profile("192.0.2.1"))
  H.eq(S.daemon.services[units()[2]], "inactive")
  local laters = H.find(journal, "later-*.json")
  H.ok(#laters >= 1)
  local archived = H.json_decode(H.read(laters[1])).state
  H.eq(archived.profiles[CONNECTION], profile("8.8.8.8"))
  H.eq(archived.units[units()[2]], "active")
  H.eq(H.b64decode(archived.files[S.files[1]].bytes), "later DNS config\n")
  local r2 = restore(journal)
  H.eq(r2.ok, true, r2.message)
end)

T("interrupted restore retries and keeps additional later writes", function()
  setup()
  local journal = preserve()
  later()
  S.daemon.fail_modify = true
  local r = restore(journal)
  H.eq(r.ok, false)
  H.eq(r.error, "CalledProcessError")
  H.eq(H.json_decode(H.read(journal .. "/restore.json")).status, "restoring")
  H.write(S.files[1], "new write after interruption")
  S.daemon.fail_modify = false
  restore(journal)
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
  local original = H.json_decode(H.read(journal .. "/checkpoint.json"))
  later()
  for _, kind in ipairs({ "bytes", "destination" }) do
    local doc = H.json_decode(H.read(journal .. "/checkpoint.json"))
    if kind == "bytes" then
      doc.before.files[S.files[1]].bytes = "Y29ycnVwdA=="
    else
      doc.before.files[S.root .. "/unrelated"] = { present = false }
    end
    local d = drive({ op = "digest_state", state = doc.before })
    doc.beforeSha256 = d.digest
    drive({ op = "save", path = journal .. "/checkpoint.json", doc = doc })
    local r = restore(journal)
    H.eq(r.ok, false, kind)
    H.eq(r.error, "ValueError", kind)
    H.eq(H.read(S.files[1]), "later DNS config\n", kind)
    H.eq(S.daemon.connections[CONNECTION], profile("8.8.8.8"), kind)
  end
end)

T("missing original connection blocks before file changes", function()
  setup()
  local journal = preserve()
  later()
  S.daemon.connections[CONNECTION] = nil
  local r = restore(journal)
  H.eq(r.ok, false)
  H.eq(r.error, "ValueError")
  H.eq(H.read(S.files[1]), "later DNS config\n")
  H.ok(not H.exists(journal .. "/restore.json"))
end)

T("corrupt existing later archive blocks overwrite", function()
  setup()
  local journal = preserve()
  later()
  local current = drive({ op = "observe", files = S.files,
    daemon = S.daemon, uid = uid() }).state
  local d = drive({ op = "digest_state", state = current })
  drive({ op = "save",
    path = journal .. "/later-" .. d.digest .. ".json",
    doc = { schema = 1, state = "corrupt" } })
  local r = restore(journal)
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
  local r = drive({ op = "preserve", base = S.base, files = S.files,
    daemon = S.daemon, uid = uid() })
  H.eq(r.ok, false)
  H.eq(r.error, "ValueError")
  H.eq(H.read(outside), "keep")
end)

T("concurrent writer after archival is preserved on retry", function()
  setup()
  local journal = preserve()
  later()
  local racy = H.b64encode("concurrent latest values")
  local r = drive({ op = "restore_race", journal = journal, base = S.base,
    files = S.files, daemon = S.daemon, uid = uid(),
    racy = { path = S.files[1], bytes_b64 = racy } })
  S.daemon = r.daemon or S.daemon
  H.eq(r.ok, false)
  H.eq(r.error, "ValueError")
  H.match(r.message, "changed after archival")
  H.eq(H.read(S.files[1]), "concurrent latest values")
  local r2 = restore(journal)
  H.eq(r2.ok, true, r2.message)
  H.eq(H.read(S.files[1]), "original DNS config\n")
end)

T("non root cli cannot enable fixture overrides or mutate native state", function()
  if uid() == 0 then H.skip("Requires an unprivileged caller") end
  setup()
  local r = H.run({ "python3", "-I", SOURCE, "preserve" }, {
    env = H.full_env({ TAMLINUX_NETWORK_RECOVERY = S.base }), timeout = 30 })
  H.ne(r.code, 0)
  H.contains(r.err, "root authorization")
  H.ok(not H.exists(S.base))
end)
