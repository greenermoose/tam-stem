--- Native policy atomic writes and later-write preservation, without elevation.
local H = require("harness")
local P = require("pydriver")

local ROOT = H.ROOT

local T = H.suite("test_native_browser_policy")

local PRE = ([==[
import importlib.util, json, os, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("browser_policy", "ROOTDIR/native/browser_policy.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
from unittest.mock import patch
]==]):gsub("ROOTDIR", ROOT .. "/src/desktop")

local function bp(script)
  return P.eval(PRE .. script, { cwd = ROOT })
end

local S
local function setup()
  local tmp = H.tmpdir("browser-policy")
  S = { root = tmp, directory = tmp .. "/managed",
    path = tmp .. "/managed/tamlinux-color.json", recovery = tmp .. "/recovery" }
  H.mkdirp(S.directory)
end

local function apply(color)
  return bp(([==[
import os as _os
uid = _os.getuid()
try:
    journal = m.apply("COLOR", ["DIRNAME"], Path("RECOV"), uid)
    emit({"journal": str(journal)})
except ValueError as error:
    emit({"error": "ValueError", "message": str(error)})
]==]):gsub("COLOR", color or "123abc"):gsub("DIRNAME", S.directory):gsub("RECOV", S.recovery))
end

T("native write and explicit restore preserve later bytes", function()
  setup()
  H.write(S.path, '{"personal":"previous"}\n')
  H.chmod("640", S.path)
  local r = apply()
  H.is_nil(r.error, r.message)
  H.eq(H.json_decode(H.read(S.path)).BrowserThemeColor, "#123abc")
  H.write(S.path, '{"personal":"later"}\n')
  local r2 = bp(([==[
import os as _os
uid = _os.getuid()
m.restore(Path("JOURNAL"), ["DIRNAME"], uid)
emit({"ok": True, "mode": oct((Path("PPATH").stat().st_mode) & 0o777)})
]==]):gsub("JOURNAL", r.journal):gsub("DIRNAME", S.directory):gsub("PPATH", S.path))
  H.eq(r2.ok, true)
  H.eq(H.read(S.path), '{"personal":"previous"}\n')
  H.eq(r2.mode, "0o640")
  local laters = H.find(r.journal, "later-*.json")
  H.ok(#laters >= 1)
  local later = H.json_decode(H.read(laters[1]))
  H.eq(H.b64decode(later.state.bytes), '{"personal":"later"}\n')
  bp(([==[
import os as _os
uid = _os.getuid()
m.restore(Path("JOURNAL"), ["DIRNAME"], uid)
emit({"ok": True})
]==]):gsub("JOURNAL", r.journal):gsub("DIRNAME", S.directory))
end)

T("absent previous policy is removed only after recovery copy", function()
  setup()
  local r = apply()
  H.is_nil(r.error, r.message)
  local r2 = bp(([==[
import os as _os
uid = _os.getuid()
m.restore(Path("JOURNAL"), ["DIRNAME"], uid)
emit({"ok": True})
]==]):gsub("JOURNAL", r.journal):gsub("DIRNAME", S.directory))
  H.eq(r2.ok, true)
  H.ok(not H.exists(S.path))
  H.ok(#H.find(r.journal, "later-*.json") >= 1)
end)

T("invalid color and link conflicts stop before any native write", function()
  setup()
  for _, color in ipairs({ "ABCDEF", "1234567", "123abc;evil" }) do
    local r = apply(color)
    H.eq(r.error, "ValueError", color)
    H.ok(not H.exists(S.recovery), color)
  end
  H.symlink("personal-unavailable-policy", S.path)
  local r = apply()
  H.eq(r.error, "ValueError")
  H.eq(H.readlink(S.path), "personal-unavailable-policy")
end)

T("missing supported browser is explicitly unavailable", function()
  setup()
  local r = bp(([==[
import os as _os
uid = _os.getuid()
try:
    m.apply("123abc", ["ABSENT"], Path("RECOV"), uid)
    emit({"raised": None})
except ValueError as error:
    emit({"raised": "ValueError", "message": str(error)})
]==]):gsub("ABSENT", S.root .. "/absent"):gsub("RECOV", S.recovery))
  H.eq(r.raised, "ValueError")
  H.match(r.message, "No supported")
end)

T("unlisted root destination in journal is refused", function()
  setup()
  local r = apply()
  H.is_nil(r.error, r.message)
  local manifest_path = r.journal .. "/manifest.json"
  local doc = H.json_decode(H.read(manifest_path))
  local outside = S.root .. "/outside"
  H.write(outside, "keep")
  doc.files[1].path = outside
  bp(([==[
m.save(Path("MPATH"), json.loads('DOCJSON'))
emit({"saved": True})
]==]):gsub("MPATH", manifest_path):gsub("DOCJSON", (H.json_encode(doc):gsub("%%", "%%%%"))))
  local r2 = bp(([==[
import os as _os
uid = _os.getuid()
try:
    m.restore(Path("JOURNAL"), ["DIRNAME"], uid)
    emit({"raised": None})
except ValueError as error:
    emit({"raised": "ValueError", "message": str(error)})
]==]):gsub("JOURNAL", r.journal):gsub("DIRNAME", S.directory))
  H.eq(r2.raised, "ValueError")
  H.eq(H.read(outside), "keep")
end)

T("preflight of all destinations prevents partial write", function()
  setup()
  local other = S.root .. "/unsafe"
  H.mkdirp(other)
  H.chmod("777", other)
  local r = bp(([==[
import os as _os
uid = _os.getuid()
try:
    m.apply("123abc", ["DIRNAME", "OTHER"], Path("RECOV"), uid)
    emit({"raised": None})
except ValueError as error:
    emit({"raised": "ValueError", "message": str(error)})
]==]):gsub("DIRNAME", S.directory):gsub("OTHER", other):gsub("RECOV", S.recovery))
  H.eq(r.raised, "ValueError")
  H.ok(not H.exists(S.path))
  H.ok(not H.exists(S.recovery))
end)

local function other_policy(key, value)
  setup()
  local other = S.directory .. "/personal-policy"
  local contents = H.json_encode({ [key] = value, OtherPolicy = true })
  H.write(other .. ".json", contents)
  return other .. ".json", contents
end

T("other managed theme policy is refused before writing", function()
  for _, c in ipairs({ { "BrowserThemeColor", "#123abc" }, { "BrowserColorScheme", "device" } }) do
    local path, contents = other_policy(c[1], c[2])
    local r = apply()
    H.eq(r.error, "ValueError", c[1])
    H.match(r.message, "theme policy.*personal%-policy")
    H.eq(H.read(path), contents)
    H.ok(not H.exists(S.path))
    H.ok(not H.exists(S.recovery))
  end
end)

T("unrelated policy is preserved", function()
  setup()
  local other = S.directory .. "/personal-policy.json"
  local original = '{"ShowHomeButton": true}\n'
  H.write(other, original)
  local r = apply()
  H.is_nil(r.error, r.message)
  H.eq(H.read(other), original)
  H.eq(H.json_decode(H.read(S.path)).BrowserThemeColor, "#123abc")
end)

T("escaped theme key is detected", function()
  setup()
  local other = S.directory .. "/escaped.json"
  local original = '{"BrowserTheme\\u0043olor":"#111111"}'
  H.write(other, original)
  local r = apply()
  H.eq(r.error, "ValueError")
  H.match(r.message, "theme policy.*escaped%.json")
  H.eq(H.read(other), original)
  H.ok(not H.exists(S.recovery))
end)

T("uninspectable other policy stops without changes", function()
  setup()
  local other = S.directory .. "/personal-policy.json"
  H.write(other, "{malformed")
  local r = apply()
  H.eq(r.error, "ValueError")
  H.match(r.message, "cannot inspect.*personal%-policy")
  H.eq(H.read(other), "{malformed")
  H.ok(not H.exists(S.path))
  H.ok(not H.exists(S.recovery))
  os.remove(other)
  H.symlink("/unavailable/personal-policy", other)
  r = apply()
  H.eq(r.error, "ValueError")
  H.match(r.message, "cannot inspect.*personal%-policy")
  H.ok(H.islink(other))
  H.ok(not H.exists(S.path))
end)

T("chromium json extensions preserve unrelated policy", function()
  setup()
  local other = S.directory .. "/comments.json"
  local contents = "{// line comment\n\"ShowHomeButton\": true, /* block */\n"
    .. "\"values\": [\"https://example.test/*literal*/\", \"BrowserThemeColor\",],}"
  H.write(other, contents)
  local r = apply()
  H.is_nil(r.error, r.message)
  H.eq(H.read(other), contents)
  H.eq(H.json_decode(H.read(S.path)).BrowserThemeColor, "#123abc")
end)

T("commented policy with escaped theme key still conflicts", function()
  setup()
  local other = S.directory .. "/comments.json"
  local contents = "{/* comment */ \"BrowserTheme\\u0043olor\": \"#111111\", // trailing\n}"
  H.write(other, contents)
  local r = apply()
  H.eq(r.error, "ValueError")
  H.match(r.message, "theme policy.*comments%.json")
  H.eq(H.read(other), contents)
  H.ok(not H.exists(S.recovery))
end)

T("malformed extensions are refused before writing", function()
  setup()
  local other = S.directory .. "/comments.json"
  for _, contents in ipairs({ "{/* unterminated", "{,}", '{"x":[,]}',
    '{"x":1,,}', '{"x":"bad\nstring"}', '{"x":NaN}' }) do
    H.write(other, contents)
    local r = apply()
    H.eq(r.error, "ValueError", contents)
    H.match(r.message, "cannot inspect.*comments%.json")
    H.eq(H.read(other), contents)
    H.ok(not H.exists(S.path))
    H.ok(not H.exists(S.recovery))
  end
end)

T("policy inspection is bounded", function()
  setup()
  for i = 0, 128 do H.write(S.directory .. "/" .. i, "{}") end
  local r = apply()
  H.eq(r.error, "ValueError")
  H.match(r.message, "Too many browser policy entries")
  H.ok(not H.exists(S.path))
  H.ok(not H.exists(S.recovery))
end)

T("other browser conflict stops before any write", function()
  setup()
  local other = S.root .. "/second-managed"
  H.mkdirp(other)
  H.write(other .. "/other.json", '{"BrowserThemeColor":"#ffffff"}')
  local r = bp(([==[
import os as _os
uid = _os.getuid()
try:
    m.apply("123abc", ["DIRNAME", "OTHER"], Path("RECOV"), uid)
    emit({"raised": None})
except ValueError as error:
    emit({"raised": "ValueError", "message": str(error)})
]==]):gsub("DIRNAME", S.directory):gsub("OTHER", other):gsub("RECOV", S.recovery))
  H.eq(r.raised, "ValueError")
  H.match(r.message, "theme policy.*other%.json")
  H.ok(not H.exists(S.path))
  H.ok(not H.exists(other .. "/tamlinux-color.json"))
  H.ok(not H.exists(S.recovery))
end)

T("read only preflight checks conflicts without creating journal", function()
  setup()
  local r = bp(([==[
import os as _os
uid = _os.getuid()
emit({"n": len(m.preflight(["DIRNAME"], uid))})
]==]):gsub("DIRNAME", S.directory))
  H.eq(r.n, 1)
  H.ok(not H.exists(S.path))
  H.ok(not H.exists(S.recovery))
  local other = S.directory .. "/other.json"
  H.write(other, '{"BrowserThemeColor":"#ffffff"}')
  r = bp(([==[
import os as _os
uid = _os.getuid()
try:
    m.preflight(["DIRNAME"], uid)
    emit({"raised": None})
except ValueError as error:
    emit({"raised": "ValueError", "message": str(error)})
]==]):gsub("DIRNAME", S.directory))
  H.eq(r.raised, "ValueError")
  H.match(r.message, "theme policy.*other%.json")
  H.ok(not H.exists(S.path))
  H.ok(not H.exists(S.recovery))
end)

T("check command is available without root and cannot apply", function()
  local out = bp([==[
calls = {"preflight": [], "apply": []}
m.preflight = lambda dirs: calls["preflight"].append(list(dirs)) or []
orig_apply = m.apply
m.apply = lambda *a, **k: calls["apply"].append([a, k])
orig_geteuid = m.os.geteuid
m.os.geteuid = lambda: 1000
m.main(["--check"])
check_calls = list(calls["preflight"])
try:
    m.main(["123abc"])
    emit({"check": check_calls, "apply_calls": calls["apply"], "raised": None})
except ValueError as error:
    emit({"check": check_calls, "apply_calls": calls["apply"],
          "raised": "ValueError", "message": str(error)})
]==])
  H.eq(out.check, { m_directories() })
  H.eq(out.apply_calls, {})
  H.eq(out.raised, "ValueError")
  H.match(out.message, "require root")
end)

function m_directories()
  return { "/etc/chromium/policies/managed", "/etc/opt/chrome/policies/managed",
    "/etc/opt/edge/policies/managed", "/etc/brave/policies/managed" }
end
