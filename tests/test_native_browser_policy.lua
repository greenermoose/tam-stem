--- Native policy atomic writes and later-write preservation, without elevation.
local ffi = require("ffi")
local H = require("harness")

local ROOT = H.ROOT
local HOME = os.getenv("HOME") or ""
package.path = ROOT .. "/../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local P = require("tam.posix")
local BP_PATH = ROOT .. "/src/desktop/native/browser_policy.lua"

local function load_bp()
  local src = assert(H.read(BP_PATH))
  src = src:gsub("^#![^\n]*\n", "\n")
  local chunk, err = loadstring(src, "@" .. BP_PATH)
  assert(chunk, err)
  return chunk("__tam_browser_policy_module__")
end

local m = load_bp()

ffi.cdef[[ unsigned int getuid(void); ]]
local UID = tonumber(ffi.C.getuid())

local T = H.suite("test_native_browser_policy")

local S
local function setup()
  local tmp = H.tmpdir("browser-policy")
  S = {
    root = tmp,
    directory = tmp .. "/managed",
    path = tmp .. "/managed/tamlinux-color.json",
    recovery = tmp .. "/recovery",
  }
  H.mkdirp(S.directory)
end

local function apply(color)
  local ok, res = pcall(m.apply, color or "123abc", { S.directory }, S.recovery, UID)
  if ok then return { journal = res } end
  return { error = "ValueError", message = tostring(res) }
end

T("native write and explicit restore preserve later bytes", function()
  setup()
  H.write(S.path, '{"personal":"previous"}\n')
  H.chmod("640", S.path)
  local r = apply()
  H.is_nil(r.error, r.message)
  H.eq(H.json_decode(H.read(S.path)).BrowserThemeColor, "#123abc")
  H.write(S.path, '{"personal":"later"}\n')
  m.restore(r.journal, { S.directory }, UID)
  H.eq(H.read(S.path), '{"personal":"previous"}\n')
  H.eq(string.format("0o%o", P.stat(S.path).perm), "0o640")
  local laters = H.find(r.journal, "later-*.json")
  H.ok(#laters >= 1)
  local later = H.json_decode(H.read(laters[1]))
  H.eq(H.b64decode(later.state.bytes), '{"personal":"later"}\n')
  m.restore(r.journal, { S.directory }, UID)
end)

T("absent previous policy is removed only after recovery copy", function()
  setup()
  local r = apply()
  H.is_nil(r.error, r.message)
  m.restore(r.journal, { S.directory }, UID)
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
  local ok, err = pcall(m.apply, "123abc", { S.root .. "/absent" }, S.recovery, UID)
  H.eq(ok, false)
  H.match(tostring(err), "No supported")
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
  m.save(manifest_path, doc)
  local ok = pcall(m.restore, r.journal, { S.directory }, UID)
  H.eq(ok, false)
  H.eq(H.read(outside), "keep")
end)

T("preflight of all destinations prevents partial write", function()
  setup()
  local other = S.root .. "/unsafe"
  H.mkdirp(other)
  H.chmod("777", other)
  local ok = pcall(m.apply, "123abc", { S.directory, other }, S.recovery, UID)
  H.eq(ok, false)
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
  local ok, err = pcall(m.apply, "123abc", { S.directory, other }, S.recovery, UID)
  H.eq(ok, false)
  H.match(tostring(err), "theme policy.*other%.json")
  H.ok(not H.exists(S.path))
  H.ok(not H.exists(other .. "/tamlinux-color.json"))
  H.ok(not H.exists(S.recovery))
end)

T("read only preflight checks conflicts without creating journal", function()
  setup()
  local rows = m.preflight({ S.directory }, UID)
  H.eq(#rows, 1)
  H.ok(not H.exists(S.path))
  H.ok(not H.exists(S.recovery))
  local other = S.directory .. "/other.json"
  H.write(other, '{"BrowserThemeColor":"#ffffff"}')
  local ok, err = pcall(m.preflight, { S.directory }, UID)
  H.eq(ok, false)
  H.match(tostring(err), "theme policy.*other%.json")
  H.ok(not H.exists(S.path))
  H.ok(not H.exists(S.recovery))
end)

T("check command is available without root and cannot apply", function()
  local check_calls = {}
  local apply_calls = {}
  local orig_preflight, orig_apply, orig_geteuid = m.preflight, m.apply, m.geteuid
  m.preflight = function(dirs) check_calls[#check_calls + 1] = dirs; return {} end
  m.apply = function(...) apply_calls[#apply_calls + 1] = { ... } end
  m.geteuid = function() return 1000 end
  local ok1 = pcall(m.main, { "--check" })
  local ok2, err2 = pcall(m.main, { "123abc" })
  m.preflight, m.apply, m.geteuid = orig_preflight, orig_apply, orig_geteuid
  H.eq(ok1, true)
  H.eq(check_calls, { m_directories() })
  H.eq(apply_calls, {})
  H.eq(ok2, false)
  H.match(tostring(err2), "require root")
end)

function m_directories()
  return {
    "/etc/chromium/policies/managed", "/etc/opt/chrome/policies/managed",
    "/etc/opt/edge/policies/managed", "/etc/brave/policies/managed",
  }
end
