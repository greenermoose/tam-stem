--- tam-pkexec, run with stand-ins: it never reaches the real pkexec.
local H = require("harness")

local SOURCE = H.ROOT .. "/src/commands/tam-pkexec/tam-pkexec"

local T = H.suite("test_pkexec")

-- A copy whose pkexec, pkttyagent and terminal are stand-ins in a new folder.
local function fixture()
  local dir = H.tmpdir("stem-pkexec")
  local text = H.read(SOURCE)
  local function swap(old, new)
    local count
    text, count = text:gsub(old, function() return new end)
    H.ok(count > 0, old)
  end
  swap("/usr/bin/pkexec", dir .. "/pkexec")
  swap("/usr/bin/pkttyagent", dir .. "/pkttyagent")
  swap("/dev/tty", dir .. "/tty")
  H.ok(not text:find("/usr/bin/pk", 1, true))
  H.write(dir .. "/tam-pkexec", text)
  H.write(dir .. "/tty", "")
  H.write(dir .. "/pkexec", [[#!/bin/sh
printf '%s\n' "$PPID" >"$LOG/parent"
printf '<%s>' "$@" >"$LOG/args"
exit "${STATUS:-0}"
]])
  -- Stays running, as the real prompt does, and closes descriptor 3 once ready.
  H.write(dir .. "/pkttyagent", [[#!/bin/sh
printf '%s\n' "$*" >"$LOG/agent-args"
printf '%s\n' "$$" >"$LOG/agent-pid"
exec 3>&- >/dev/null 2>&1
exec sleep 30
]])
  for _, name in ipairs({ "tam-pkexec", "pkexec", "pkttyagent" }) do
    H.eq(H.run({ "chmod", "755", dir .. "/" .. name }).code, 0)
  end
  return dir
end

local function call(dir, env, ...)
  local argv = { "env", "-u", "DISPLAY", "-u", "WAYLAND_DISPLAY", "LOG=" .. dir }
  for _, item in ipairs(env) do argv[#argv + 1] = item end
  argv[#argv + 1] = dir .. "/tam-pkexec"
  for _, item in ipairs({ ... }) do argv[#argv + 1] = item end
  return H.run(argv, { timeout = 10 })
end

T("keeps arguments and exit status", function()
  local dir = fixture()
  local r = call(dir, { "STATUS=126" }, "/usr/bin/true", "two words", "", "--x")
  H.eq(r.code, 126, r.err)
  H.eq(H.read(dir .. "/args"), "</usr/bin/true><two words><><--x>")
end)

T("asks on the console and stops the prompt", function()
  local dir = fixture()
  H.eq(call(dir, {}, "/usr/bin/true").code, 0)
  -- Polkit looks for the prompt under the parent of pkexec.
  local parent = H.read(dir .. "/parent"):match("%d+")
  H.contains(H.read(dir .. "/agent-args"), "--process " .. parent .. " ")
  local pid = H.read(dir .. "/agent-pid"):match("%d+")
  H.ne(H.run({ "sh", "-c", 'kill -0 "$1"', "sh", pid }).code, 0)
end)

T("starts no prompt on a desktop", function()
  for _, name in ipairs({ "DISPLAY=:0", "WAYLAND_DISPLAY=wayland-1" }) do
    local dir = fixture()
    H.eq(call(dir, { name }, "/usr/bin/true").code, 0)
    H.ok(H.exists(dir .. "/args"))
    H.ok(not H.exists(dir .. "/agent-args"), name)
  end
end)
