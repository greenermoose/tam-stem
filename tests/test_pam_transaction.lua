--- PAM transaction: checkpoint, transform, restore and retry behavior.
local H = require("harness")
local P = require("pydriver")

local ROOT = H.ROOT
local SCRIPT = ROOT .. "/src/desktop/native/pam-transaction.py"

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

local PRE = ([==[
import importlib.util, json, os, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("pam_transaction", "SCRIPTPATH")
pam = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pam)
]==]):gsub("SCRIPTPATH", SCRIPT)

local S
local function setup()
  local tmp = H.tmpdir("pam-tx")
  S = { root = tmp .. "/root", checkpoint = tmp .. "/checkpoint",
    preserve = tmp .. "/preserved-current" }
  H.mkdirp(S.root .. "/etc/pam.d")
  S.sddm = S.root .. "/etc/pam.d/sddm"
  S.autologin = S.root .. "/etc/pam.d/sddm-autologin"
  H.write(S.sddm, SDDM)
  H.write(S.autologin, AUTOLOGIN)
  H.chmod("640", S.sddm)
  H.chmod("600", S.autologin)
end

local function cli(...)
  local argv = { "python3", "-I", SCRIPT }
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
  local out = P.eval(PRE .. [==[
import hashlib
emit({"sddm": pam.BASELINE["etc/pam.d/sddm"]["sha256"],
      "autologin": pam.BASELINE["etc/pam.d/sddm-autologin"]["sha256"]})
]==], { cwd = ROOT })
  H.eq(out.sddm, H.sha256(tmp .. "/sddm"))
  H.eq(out.autologin, H.sha256(tmp .. "/autologin"))
end)

local function transform(which, n, name)
  local out = P.eval((PRE .. [==[
import base64
data = {"sddm": "SDDMB64", "autologin": "AUTOB64"}
raw = base64.b64decode(data["WHICH"])
emit({"out": base64.b64encode(pam.transform(raw, NNUM, "PNAME")).decode()})
]==]):gsub("SDDMB64", H.b64encode(SDDM)):gsub("AUTOB64", H.b64encode(AUTOLOGIN))
    :gsub("WHICH", which):gsub("NNUM", tostring(n)):gsub("PNAME", name), { cwd = ROOT })
  return H.b64decode(out.out)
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
  local out = P.eval((PRE .. [==[
from unittest import mock
root = Path("ROOTDIR")
checkpoint = Path("CKPT")
with mock.patch.object(pam, "write_record", side_effect=OSError("simulated checkpoint interruption")):
    try:
        pam.apply(root, checkpoint)
        emit({"raised": None})
    except OSError as error:
        emit({"raised": "OSError", "message": str(error)})
]==]):gsub("ROOTDIR", S.root):gsub("CKPT", S.checkpoint), { cwd = ROOT })
  H.eq(out.raised, "OSError")
  H.match(out.message, "simulated checkpoint interruption")
  H.ok(not H.exists(S.checkpoint))
  H.eq(cli_apply().code, 0)
  H.eq(H.json_decode(H.read(S.checkpoint .. "/transaction.json")).state, "applied")
end)

T("retry completes after interruption between files", function()
  setup()
  local out = P.eval((PRE .. [==[
from unittest import mock
root = Path("ROOTDIR")
checkpoint = Path("CKPT")
writer = pam.write_atomic
calls = []
def interrupted(*args):
    calls.append(1)
    if len(calls) == 2:
        raise OSError("simulated interruption")
    return writer(*args)
with mock.patch.object(pam, "write_atomic", side_effect=interrupted):
    try:
        pam.apply(root, checkpoint)
        emit({"raised": None, "sddm": (root / "etc/pam.d/sddm").read_bytes().decode(),
              "autologin": (root / "etc/pam.d/sddm-autologin").read_bytes().decode()})
    except OSError as error:
        emit({"raised": "OSError", "message": str(error),
              "sddm": (root / "etc/pam.d/sddm").read_bytes().decode(),
              "autologin": (root / "etc/pam.d/sddm-autologin").read_bytes().decode()})
]==]):gsub("ROOTDIR", S.root):gsub("CKPT", S.checkpoint), { cwd = ROOT })
  H.eq(out.raised, "OSError")
  H.match(out.message, "simulated interruption")
  H.eq(out.sddm, transform("sddm", 1, "sddm"))
  H.eq(out.autologin, AUTOLOGIN)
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
  local out = P.eval((PRE .. [==[
from unittest import mock
root = Path("ROOTDIR")
checkpoint = Path("CKPT")
preserve = Path("PRESERVEDIR")
writer = pam.write_atomic
calls = []
def interrupted(*args):
    calls.append(1)
    if len(calls) == 2:
        raise OSError("simulated restore interruption")
    return writer(*args)
with mock.patch.object(pam, "write_atomic", side_effect=interrupted):
    try:
        pam.restore(root, checkpoint, preserve)
        emit({"raised": None})
    except OSError as error:
        emit({"raised": "OSError", "message": str(error)})
]==]):gsub("ROOTDIR", S.root):gsub("CKPT", S.checkpoint)
    :gsub("PRESERVEDIR", S.preserve), { cwd = ROOT })
  H.eq(out.raised, "OSError")
  H.match(out.message, "simulated restore interruption")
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
  local out = P.eval((PRE .. [==[
from unittest import mock
results = []
with mock.patch.object(pam.subprocess, "run",
                       return_value=mock.Mock(returncode=0, stdout="active\n")):
    try:
        pam.require_stopped_sddm()
        results.append(None)
    except PermissionError as error:
        results.append(str(error))
with mock.patch.object(pam.subprocess, "run",
                       return_value=mock.Mock(returncode=4, stdout="")):
    try:
        pam.require_stopped_sddm()
        results.append(None)
    except PermissionError as error:
        results.append(str(error))
emit({"results": results})
]==]), { cwd = ROOT })
  H.eq(#out.results, 2)
  H.match(out.results[1], "must be verified inactive")
  H.match(out.results[2], "must be verified inactive")
end)
