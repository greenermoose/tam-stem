--- Exercise the native entry against the installed user endpoint without UWSM.
local H = require("harness")

local ROOT = H.ROOT
local ENTRY = ROOT .. "/src/desktop/native/integration/session"

local T = H.suite("test_native_login")

T("renamed endpoint preserves spaced home and exit status", function()
  local dir = H.tmpdir("login home ")
  local endpoint = dir .. "/.local/bin/tam-desktop"
  H.mkdirp(dir .. "/.local/bin")
  H.write(endpoint, '#!/bin/sh\nprintf "%s\\n" "$HOME"\nexit 23\n')
  H.chmod("755", endpoint)
  local r = H.run({ "sh", ENTRY }, { env = H.full_env({ HOME = dir }) })
  H.eq(r.code, 23)
  H.eq(r.out, dir .. "\n")
end)

T("old endpoint cannot hide missing new generation", function()
  local dir = H.tmpdir("login-home")
  local endpoint = dir .. "/.local/bin/tamlinux-hyprland-session"
  H.mkdirp(dir .. "/.local/bin")
  H.write(endpoint, '#!/bin/sh\necho stale\n')
  H.chmod("755", endpoint)
  local r = H.run({ "sh", ENTRY }, { env = H.full_env({ HOME = dir }) })
  H.eq(r.code, 1)
  H.eq(r.out, "")
  H.contains(r.err, "Install the Tamlinux user generation")
end)
