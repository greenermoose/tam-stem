-- Sharing, with LocalSend and both ways of starting it replaced by recorders.
package.path = "../../../tests/lua/?.lua;../../../../libtam/lua/?.lua;/usr/share/tamlinux/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local RECORDER = '#!/bin/bash\nprintf "%s\\n" "${0##*/}${*:+ $*}" >>"$TEST_LOG"\n'
local suite = T.suite("tam-menu-share")

local function share(init, missing)
  local code, log
  T.with_tempdir(function(root)
    local bin = root .. "/bin"
    H.mkdirp(bin)
    H.write(root .. "/log", "")
    for _, name in ipairs({ "localsend", "systemd-run", "tam-notification-send" }) do
      if name ~= missing then
        H.write(bin .. "/" .. name, RECORDER)
        H.chmod("755", bin .. "/" .. name)
      end
    end
    H.write(bin .. "/setsid", '#!/bin/bash\n"$@"\n')
    H.chmod("755", bin .. "/setsid")
    -- The share is detached. Wait, within a bound, for its record.
    code = P.run({ "/bin/bash", "-c", [=[
"$1" file "a b" "-c"; code=$?
for ((i = 0; i < 250; i++)); do
  [[ -s $TEST_LOG ]] && exit "$code"
  /bin/sleep 0.02
done
exit 99
]=], "test", "./tam-menu-share" }, { env = { PATH = bin, TEST_LOG = root .. "/log", TAM_SESSION_INIT = init },
      clear_env = true, timeout = 20 }).code
    log = H.read(root .. "/log")
  end)
  return code, log
end

for _, init in ipairs({ "openrc", "runit" }) do
  suite.test(init .. " starts LocalSend itself", function()
    local code, log = share(init)
    T.eq(code, 0)
    T.eq(log, "localsend --headless send a b -c\n")
  end)
  suite.test(init .. " reports a missing LocalSend", function()
    local code, log = share(init, "localsend")
    T.eq(code, 1)
    T.ok(log:find("LocalSend is not installed", 1, true), log)
  end)
end

suite.test("systemd keeps its own service", function()
  local code, log = share("")
  T.eq(code, 0)
  T.eq(log, "systemd-run --user --quiet --collect localsend --headless send a b -c\n")
end)

return suite
