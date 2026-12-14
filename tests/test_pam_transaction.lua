--- PAM transaction: checkpoint, transform, restore and retry behavior.
local H = require("harness")

local ROOT = H.ROOT
local HOME = os.getenv("HOME") or ""
package.path = ROOT .. "/../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local SCRIPT = ROOT .. "/src/desktop/native/pam-transaction.lua"

local function load_pam()
  local src = assert(H.read(SCRIPT))
  src = src:gsub("^#![^\n]*\n", "\n")
  local chunk, err = loadstring(src, "@" .. SCRIPT)
  assert(chunk, err)
  return chunk("__tam_pam_transaction_module__")
end

local pam = load_pam()

local T = H.suite("test_pam_transaction")

local SDDM = "#%PAM-1.0\n\n"
  .. "auth        include     system-login\n"
  .. "-auth       optional    pam_kwallet5.so\n\n"
  .. "account     include     system-login\n\n"
  .. "password    include     system-login\n\n"
  .. "session     optional    pam_keyinit.so          force revoke\n"
  .. "session     include     system-login\n"
  .. "-session    optional    pam_gnome_keyring.so    auto_start\n"
  .. "-session    optional    pam_kwallet5.so         auto_start\n"
local AUTOLOGIN = "#%PAM-1.0\n"
  .. "auth        required    pam_env.so\n"
  .. "auth        required    pam_shells.so\n"
  .. "auth        required    pam_nologin.so\n"
  .. "auth        required    pam_permit.so\n"
  .. "auth        required    pam_faillock.so authsucc\n"
  .. "-auth       optional    pam_gnome_keyring.so\n"
  .. "-auth       optional    pam_kwallet5.so\n"
  .. "account     include     system-local-login\n"
  .. "password    include     system-local-login\n"
  .. "session     include     system-local-login\n"
  .. "-session    optional    pam_gnome_keyring.so auto_start\n"
  .. "-session    optional    pam_kwallet5.so auto_start\n"

local S
local function setup()
  local tmp = H.tmpdir("pam-tx")
  S = {
    root = tmp .. "/root",
    checkpoint = tmp .. "/checkpoint",
    preserve = tmp .. "/preserved-current",
  }
  H.mkdirp(S.root .. "/etc/pam.d")
  S.sddm = S.root .. "/etc/pam.d/sddm"
  S.autologin = S.root .. "/etc/pam.d/sddm-autologin"
  H.write(S.sddm, SDDM)
  H.write(S.autologin, AUTOLOGIN)
  H.chmod("640", S.sddm)
  H.chmod("600", S.autologin)
end

local function cli(...)
  local argv = { "/usr/bin/luajit", "-E", SCRIPT }
  for _, a in ipairs({ ... }) do argv[#argv + 1] = a end
  return H.run(argv, { timeout = 30 })
end

local function cli_apply()
  return cli("--root", S.root, "apply", "--checkpoint", S.checkpoint)
end

T("baseline hashes pin reviewed inputs", function()
  local tmp = H.tmpdir("pam-base")
  H.write(tmp .. "/sddm", SDDM)
  H.write(tmp .. "/autologin", AUTOLOGIN)
  H.eq(pam.BASELINE["etc/pam.d/sddm"].sha256, H.sha256(tmp .. "/sddm"))
  H.eq(pam.BASELINE["etc/pam.d/sddm-autologin"].sha256, H.sha256(tmp .. "/autologin"))
end)

local function transform(which, n, name)
  return pam.transform(which == "sddm" and SDDM or AUTOLOGIN, n, name)
end

T("apply removes only three hooks and preserves metadata", function()
  setup()
  H.eq(cli_apply().code, 0)
  H.eq(H.read(S.sddm), transform("sddm", 1, "sddm"))
  H.eq(H.read(S.autologin), transform("autologin", 2, "sddm-autologin"))
  H.eq(H.stat_mode(S.sddm), "640")
  H.eq(H.stat_mode(S.autologin), "600")
  local record = H.json_decode(H.read(S.checkpoint .. "/transaction.json"))
  H.eq(record.state, "applied")
  local nfiles = 0
  for _ in pairs(record.files) do nfiles = nfiles + 1 end
  H.eq(nfiles, 2)
end)

T("input drift refuses before checkpoint or writes", function()
  setup()
  H.write(S.autologin, H.read(S.autologin) .. "# later package change\n")
  local original_sddm = H.read(S.sddm)
  local original_autologin = H.read(S.autologin)
  local r = cli_apply()
  H.eq(r.code, 1)
  H.contains(r.err, "baseline hash drift")
  H.ok(not H.exists(S.checkpoint))
  H.eq(H.read(S.sddm), original_sddm)
  H.eq(H.read(S.autologin), original_autologin)
end)

T("interrupted checkpoint creation can be retried", function()
  setup()
  local orig = pam.write_record
  pam.write_record = function() error("simulated checkpoint interruption") end
  local ok, err = pcall(pam.apply, S.root, S.checkpoint)
  pam.write_record = orig
  H.eq(ok, false)
  H.match(tostring(err), "simulated checkpoint interruption")
  H.ok(not H.exists(S.checkpoint))
  H.eq(cli_apply().code, 0)
  H.eq(H.json_decode(H.read(S.checkpoint .. "/transaction.json")).state, "applied")
end)

T("retry completes after interruption between files", function()
  setup()
  local orig = pam.write_atomic
  local calls = 0
  pam.write_atomic = function(...)
    calls = calls + 1
    if calls == 2 then error("simulated interruption") end
    return orig(...)
  end
  local ok, err = pcall(pam.apply, S.root, S.checkpoint)
  pam.write_atomic = orig
  H.eq(ok, false)
  H.match(tostring(err), "simulated interruption")
  H.eq(H.read(S.sddm), transform("sddm", 1, "sddm"))
  H.eq(H.read(S.autologin), AUTOLOGIN)
  H.eq(cli_apply().code, 0)
  H.eq(H.read(S.autologin), transform("autologin", 2, "sddm-autologin"))
  H.eq(H.json_decode(H.read(S.checkpoint .. "/transaction.json")).state, "applied")
end)

T("restore archives later writes before restoring originals", function()
  setup()
  H.eq(cli_apply().code, 0)
  local later = H.read(S.autologin) .. "# later local write\n"
  H.write(S.autologin, later)
  local r = cli("--root", S.root, "restore", "--checkpoint", S.checkpoint,
    "--preserve-current", S.preserve)
  H.eq(r.code, 0, r.err)
  H.eq(H.read(S.sddm), SDDM)
  H.eq(H.read(S.autologin), AUTOLOGIN)
  H.eq(H.read(S.preserve .. "/sddm-autologin.bytes"), later)
  local later_file = S.preserve .. "/later-bytes.check"
  H.write(later_file, later)
  local preserved = H.json_decode(H.read(S.preserve .. "/preserved.json"))
  H.eq(preserved.files["etc/pam.d/sddm-autologin"].sha256, H.sha256(later_file))
end)

T("restore retry finishes after interruption", function()
  setup()
  H.eq(cli_apply().code, 0)
  local orig = pam.write_atomic
  local calls = 0
  pam.write_atomic = function(...)
    calls = calls + 1
    if calls == 2 then error("simulated restore interruption") end
    return orig(...)
  end
  local ok, err = pcall(pam.restore, S.root, S.checkpoint, S.preserve)
  pam.write_atomic = orig
  H.eq(ok, false)
  H.match(tostring(err), "simulated restore interruption")
  local r = cli("--root", S.root, "restore", "--checkpoint", S.checkpoint,
    "--preserve-current", S.preserve)
  H.eq(r.code, 0, r.err)
  H.eq(H.read(S.sddm), SDDM)
  H.eq(H.read(S.autologin), AUTOLOGIN)
end)

T("refuses symlink pam file", function()
  setup()
  os.remove(S.sddm)
  H.symlink(S.autologin, S.sddm)
  local r = cli_apply()
  H.eq(r.code, 1)
  H.match(r.err, "non%-regular")
  H.ok(not H.exists(S.checkpoint))
end)

T("live operation refuses active or unverifiable sddm", function()
  local orig = pam.run_systemctl
  pam.run_systemctl = function() return { code = 0, stdout = "active\n", stderr = "" } end
  local ok1, err1 = pcall(pam.require_stopped_sddm)
  pam.run_systemctl = function() return { code = 4, stdout = "", stderr = "" } end
  local ok2, err2 = pcall(pam.require_stopped_sddm)
  pam.run_systemctl = orig
  H.eq(ok1, false)
  H.match(tostring(err1), "must be verified inactive")
  H.eq(ok2, false)
  H.match(tostring(err2), "must be verified inactive")
end)
