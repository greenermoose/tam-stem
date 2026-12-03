--- Console welcome identity rendering and agetty expansion.
local H = require("harness")

local ROOT = H.ROOT
local SUBJECT = ROOT .. "/src/desktop/session/console-welcome.py"

local T = H.suite("test_console_welcome")

local function render(args, extra_env)
  local argv = { "python3", "-I", SUBJECT }
  for _, a in ipairs(args or {}) do argv[#argv + 1] = a end
  local env = extra_env
  return H.run(argv, { env = env, timeout = 30 })
end

T("selected identity and generic fallback", function()
  local r = render({ "--cultivar", "Blue Sparkler", "--version", "0.5.5" })
  H.eq(r.code, 0, r.err)
  H.contains(r.out, "Welcome to Tamlinux 0.5.5!")
  H.contains(r.out, "Cultivar:  Blue Sparkler\n")
  r = render({})
  H.eq(r.code, 0, r.err)
  H.ok(not r.out:find("Cultivar:", 1, true), r.out)
  H.contains(r.out, "Welcome to Tamlinux!")
  r = render({ "--version", "0.6.19" })
  H.eq(r.code, 0, r.err)
  H.contains(r.out, "Welcome to Tamlinux 0.6.19!")
  r = render({ "--cultivar", "Blue Sparkler", "--version", "0.5.5" })
  for i = 1, #r.out do
    H.ok(r.out:byte(i) < 128, "non-ascii output")
  end
  H.contains(r.out, "After login, type hi then press Return (or Enter).")
  r = render({ "--cultivar", "Blue Sparkler" })
  H.ne(r.code, 0)
end)

T("rejects agetty escapes and control characters", function()
  for _, bad in ipairs({ "Blue\\n", "Blue\nSparkler", "\x1b[2J", "", string.rep("X", 81) }) do
    local r = render({ "--cultivar", bad, "--version", "0.5.5" })
    H.ne(r.code, 0, string.format("%q", bad))
  end
end)

T("agetty expands host and kernel", function()
  local tmp = H.tmpdir("welcome")
  local r = render({ "--cultivar", "Blue Sparkler", "--version", "0.5.5" })
  H.eq(r.code, 0, r.err)
  local issue = tmp .. "/welcome.issue"
  H.write(issue, r.out)
  local spec = tmp .. "/spec.json"
  H.write(spec, H.json_encode({ argv = { "agetty", "--show-issue", "--issue-file", issue },
    timeout = 15 }))
  local cap = H.run({ "python3", "-I", ROOT .. "/tests/lua/pty_capture.py", spec },
    { timeout = 30 })
  H.eq(cap.code, 0, cap.err)
  local result = H.b64decode(H.json_decode(cap.out).output_b64)
  H.contains(result, "       /\\\r\n      /\\/\\\r\n     ///\\\\\\       Welcome to Tamlinux 0.5.5!")
  H.contains(result, "Cultivar:  Blue Sparkler\r\n")
  local un = H.run({ "uname", "-r" })
  H.contains(result, "Kernel:    " .. (un.out:gsub("%s+$", "")))
  H.not_contains(result, "\\S{PRETTY_NAME}")
  H.not_contains(result, "\\S{BUILD_ID}")
end)
