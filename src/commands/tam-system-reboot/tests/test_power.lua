-- Restart and shut down, with every power command replaced by a recorder.
-- PATH holds only the recorders, so no real one can run.
package.path = "../../../tests/lua/?.lua;../../../../libtam/lua/?.lua;/usr/share/tamlinux/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local posix = require("tam.posix")
local suite = T.suite("tam-system-power")

local RECORDER = [=[#!/bin/bash
printf '%s\n' "${0##*/}${*:+ $*}" >>"$TEST_LOG"
if [[ ${0##*/} == "${TEST_FAIL:-}" ]]; then exit 1; fi
]=]
local SETSID = [=[#!/bin/bash
printf 'setsid\n' >>"$TEST_LOG"
"$@"
printf 'ended %s\n' "$?" >>"$TEST_LOG"
]=]

local function run(name, env, last)
  local lines
  T.with_tempdir(function(root)
    local bin, log = root .. "/bin", root .. "/log"
    H.mkdirp(bin)
    for _, tool in ipairs({ "systemd-run", "systemctl", "loginctl", "tam-osd", "tam-window-close-all", "sleep", "setsid" }) do
      H.write(bin .. "/" .. tool, tool == "setsid" and SETSID or RECORDER)
      H.chmod("755", bin .. "/" .. tool)
    end
    local e = { PATH = bin, TEST_LOG = log, LANG = "C" }
    for k, v in pairs(env) do e[k] = v end
    -- The path without systemd is detached: wait, within a bound, for its last record
    -- before returning, because the runner then ends the process group.
    local r = P.run({ "/bin/bash", "-c", [=[
"$1"; code=$?
for ((i = 0; i < 250; i++)); do
  while IFS= read -r line; do [[ $line == *"$2"* ]] && exit "$code"; done <"$TEST_LOG"
  /bin/sleep 0.02
done
exit 99
]=], "test", posix.realpath("../" .. name .. "/" .. name), last }, { env = e, clear_env = true, timeout = 20 })
    lines = H.splitlines(H.read(log))
    while lines[#lines] == "" do lines[#lines] = nil end
    lines.code = r.code
  end)
  return lines
end

for _, c in ipairs({
  { "tam-system-reboot", "reboot", "-i reboot -m Rebooting", "-i reboot -m Could not reboot" },
  { "tam-system-shutdown", "poweroff", "-i shutdown -m Shutting down", "-i shutdown -m Could not shut down" },
}) do
  local name, verb, busy, failed = c[1], c[2], c[3], c[4]
  for _, init in ipairs({ "openrc", "runit" }) do
  suite.test(name .. " asks elogind after closing windows on " .. init, function()
    T.eq(run(name, { TAM_SESSION_INIT = init }, "ended"), {
      "setsid", "tam-osd " .. busy .. " -d 5000", "tam-window-close-all", "sleep 1",
      "loginctl " .. verb .. " --no-wall", "ended 0", code = 0,
    })
  end)
  suite.test(name .. " reports a refusal on " .. init, function()
    T.eq(run(name, { TAM_SESSION_INIT = init, TEST_FAIL = "loginctl" }, "ended"), {
      "setsid", "tam-osd " .. busy .. " -d 5000", "tam-window-close-all", "sleep 1",
      "loginctl " .. verb .. " --no-wall", "tam-osd " .. failed .. " -d 5000", "ended 1", code = 0,
    })
  end)
  end
  suite.test(name .. " keeps the systemd timer", function()
    T.eq(run(name, {}, "sleep 1"), {
      "systemd-run --user --collect --quiet --on-active=2s --timer-property=AccuracySec=100ms systemctl " .. verb .. " --no-wall",
      "tam-osd " .. busy .. " -d 5000", "tam-window-close-all", "sleep 1", code = 0,
    })
    T.eq(run(name, { TEST_FAIL = "systemd-run" }, "systemd-run").code, 1)
  end)
end

return suite
