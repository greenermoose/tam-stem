-- Audio restart, with systemctl and wpctl replaced by recorders.
package.path = "../../../tests/lua/?.lua;../../../../libtam/lua/?.lua;/usr/share/tamlinux/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local RECORDER = '#!/bin/bash\nprintf "%s\\n" "${0##*/}${*:+ $*}" >>"$TEST_LOG"\n'
local suite = T.suite("tam-restart-audio")

-- sleep stands in for the session owner: it answers a request by removing it.
local OWNER = [=[#!/bin/bash
[[ -n ${ANSWER:-} && -e $XDG_RUNTIME_DIR/tam-pane-session.restart-audio ]] || exit 0
printf 'owner\n' >>"$TEST_LOG"
/bin/rm "$XDG_RUNTIME_DIR/tam-pane-session.restart-audio"
]=]

local function restart(env, ready)
  local r, log, left
  T.with_tempdir(function(root)
    local bin = root .. "/bin"
    H.mkdirp(bin)
    H.write(root .. "/log", "")
    for _, name in ipairs({ "systemctl", "wpctl" }) do
      H.write(bin .. "/" .. name, RECORDER)
      H.chmod("755", bin .. "/" .. name)
    end
    H.write(bin .. "/sleep", OWNER)
    H.chmod("755", bin .. "/sleep")
    if ready then H.write(root .. "/tam-pane-session.ready", "") end
    local e = { PATH = bin .. ":/usr/bin:/bin", TEST_LOG = root .. "/log", XDG_RUNTIME_DIR = root, HOME = root }
    for k, v in pairs(env) do e[k] = v end
    r = P.run({ "/bin/bash", "./tam-restart-audio" }, { env = e, clear_env = true, timeout = 30 })
    log = H.read(root .. "/log")
    left = H.exists(root .. "/tam-pane-session.restart-audio")
  end)
  return r, log, left
end

for _, init in ipairs({ "openrc", "runit" }) do
  suite.test(init .. " asks the session owner", function()
    local r, log, left = restart({ TAM_SESSION_INIT = init, ANSWER = "1" }, true)
    T.eq(r.code, 0, r.stderr)
    T.eq(log, "owner\nwpctl status\nwpctl status\n")
    T.ok(not left)
  end)
  suite.test(init .. " reports an owner that does not answer", function()
    local r, log, left = restart({ TAM_SESSION_INIT = init }, true)
    T.ok(r.stderr:find("did not restart the audio services", 1, true), r.stderr)
    T.ok(not log:find("systemctl", 1, true))
    T.ok(not left)
  end)
  suite.test(init .. " reports that no session is running", function()
    local r = restart({ TAM_SESSION_INIT = init })
    T.ok(r.stderr:find("No Tamlinux desktop session is running", 1, true), r.stderr)
  end)
end

suite.test("systemd restarts the user services", function()
  local r, log = restart({})
  T.eq(r.code, 0, r.stderr)
  T.eq(log, "systemctl --user restart wireplumber.service pipewire.service pipewire-pulse.service\nwpctl status\nwpctl status\n")
end)

return suite
