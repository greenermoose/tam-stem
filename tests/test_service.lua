--- tam-service with stand-ins for systemd, OpenRC and runit. The copy it runs
--- looks for all of them in a new folder and never becomes root.
local H = require("harness")

local SOURCE = H.ROOT .. "/src/commands/tam-service/tam-service"
local T = H.suite("test_service")

local STUBS = {
  -- The file "state" holds "ActiveState UnitFileState" of demo.service.
  systemctl = [==[
unit=${*: -1}
case $1 in
show)
  [[ ! -e $D/silent ]] || exit 1
  if [[ $unit == demo.service ]]; then
    read -r active file <"$D/state"
    printf 'LoadState=loaded\nActiveState=%s\nUnitFileState=%s\n' "$active" "$file"
  elif [[ $unit == demo.socket && -e $D/socket ]]; then
    read -r active file <"$D/socket"
    printf 'LoadState=loaded\nActiveState=%s\nUnitFileState=%s\n' "$active" "$file"
  else
    printf 'LoadState=not-found\nActiveState=inactive\nUnitFileState=\n'
  fi ;;
enable) [[ -e $D/stuck ]] || echo active enabled >"$D/state" ;;
disable)
  [[ -e $D/stuck ]] || echo inactive disabled >"$D/state"
  [[ ! -e $D/socket || $* != *demo.socket* ]] || echo inactive disabled >"$D/socket" ;;
esac
]==],
  ["rc-service"] = [==[
case $2 in
status) exit "$(<"$D/status")" ;;
start | restart) [[ -e $D/stuck ]] || echo 0 >"$D/status" ;;
stop) [[ -e $D/stuck ]] || echo 3 >"$D/status" ;;
esac
]==],
  ["rc-update"] = [==[
case $1 in
add) ln -s /none "$D/etc/runlevels/$3/$2" ;;
del) rm "$D/etc/runlevels/$3/$2" ;;
esac
]==],
  sv = [==[
case $1 in
status) cat "$D/status" ;;
start | restart) [[ -e $D/stuck ]] || echo "run: demo: (pid 1) 1s" >"$D/status" ;;
stop) [[ -e $D/stuck ]] || echo "down: demo: 1s" >"$D/status" ;;
esac
]==],
  -- Stands in for the runsv that opens the pipe.
  mkfifo = '/usr/bin/mkfifo "$@"; (exec <"${*: -1}") >/dev/null 2>&1 &\n',
}

local function has(text, part) H.ok(text:find(part, 1, true) ~= nil, part .. "\nnot in:\n" .. text) end

local function computer(manager)
  local dir = H.tmpdir("stem-service")
  local folders = { "bin", "var/service" }
  if manager == "systemd" then folders[#folders + 1] = "run/systemd/system" end
  if manager == "openrc" then
    for _, name in ipairs({ "run/openrc", "etc/init.d", "etc/runlevels/default", "etc/runlevels/boot" }) do
      folders[#folders + 1] = name
    end
  end
  if manager == "runit" then folders[#folders + 1] = "run/runit"; folders[#folders + 1] = "etc/sv/demo" end
  for _, name in ipairs(folders) do H.eq(H.run({ "mkdir", "-p", dir .. "/" .. name }).code, 0) end

  local text = H.read(SOURCE)
  local function swap(old, new)
    local count
    text, count = text:gsub(old, function() return new end)
    H.ok(count > 0, old)
  end
  swap("/run/systemd/system", dir .. "/run/systemd/system")
  swap("%[%[ %-d /run/openrc", "[[ -d " .. dir .. "/run/openrc")
  swap("%[%[ %-d /run/runit", "[[ -d " .. dir .. "/run/runit")
  swap("/etc/init%.d", dir .. "/etc/init.d")
  swap("/etc/runlevels", dir .. "/etc/runlevels")
  swap("/etc/sv", dir .. "/etc/sv")
  swap("/var/service", dir .. "/var/service")
  swap("%(%( EUID == 0 %)%) && return", "return")
  H.write(dir .. "/tam-service", text)
  for name, body in pairs(STUBS) do
    H.write(dir .. "/bin/" .. name, '#!/bin/bash\necho "' .. name .. ' $*" >>"$D/calls"\n' .. body)
    H.eq(H.run({ "chmod", "755", dir .. "/bin/" .. name }).code, 0)
  end
  local c = { dir = dir }
  function c.file(name, value) H.write(dir .. "/" .. name, value .. "\n") end
  function c.call(...)
    local r = H.run({ "env", "D=" .. dir, "PATH=" .. dir .. "/bin:/usr/bin:/bin", "bash", dir .. "/tam-service", ... },
      { timeout = 10 })
    r.text = r.out .. r.err
    return r
  end
  function c.status(expected) H.eq((c.call("status", "demo").out:gsub("\n$", "")), expected) end
  function c.exists(name) return H.run({ "test", "-L", dir .. "/" .. name }).code == 0 end
  return c
end

-- The same story for each manager, starting from a service that is on.
local ON = {
  systemd = function(c) c.file("state", "active enabled") end,
  openrc = function(c)
    c.file("etc/init.d/demo", "")
    c.file("status", "0")
    H.eq(H.run({ "ln", "-s", "/none", c.dir .. "/etc/runlevels/default/demo" }).code, 0)
  end,
  runit = function(c)
    c.file("status", "run: demo: (pid 1) 5s")
    H.eq(H.run({ "ln", "-s", c.dir .. "/etc/sv/demo", c.dir .. "/var/service/demo" }).code, 0)
  end,
}

for manager, turn_on in pairs(ON) do
  T(manager .. ": off, on and restart", function()
    local c = computer(manager)
    turn_on(c)
    c.status("running=yes boot=yes")
    H.eq(c.call("enabled", "demo").code, 0)
    local r = c.call("off", "demo")
    H.eq(r.code, 0, r.text)
    c.status("running=no boot=no")
    H.eq(c.call("enabled", "demo").code, 1)
    r = c.call("on", "demo")
    H.eq(r.code, 0, r.text)
    c.status("running=yes boot=yes")
    H.eq(c.call("restart", "demo").code, 0)
    H.eq(c.call("reload", "demo").code, 0)
  end)

  T(manager .. ": a change that did not work is not called done", function()
    local c = computer(manager)
    turn_on(c)
    c.file("stuck", "")
    local r = c.call("off", "demo")
    H.eq(r.code, 1, r.text)
    has(r.err, "demo is still running")
  end)

  T(manager .. ": a service that is not installed", function()
    local c = computer(manager)
    H.eq(c.call("status", "other").code, 3)
    H.eq(c.call("enabled", "other").code, 1)
    H.eq(c.call("off", "other").code, 0)
    local r = c.call("on", "other")
    H.eq(r.code, 3)
    has(r.err, "other is not installed")
  end)
end

T("systemd: a socket counts, and no answer is not off", function()
  local c = computer("systemd")
  c.file("state", "inactive disabled")
  c.file("socket", "active enabled")
  c.status("running=yes boot=yes")
  H.eq(c.call("off", "demo").code, 0)
  c.status("running=no boot=no")
  c.file("silent", "")
  local r = c.call("off", "demo")
  H.eq(r.code, 1)
  has(r.err, "does not answer")
end)

T("a state that cannot be read is not off", function()
  local c = computer("openrc")
  ON.openrc(c)
  c.file("status", "32")
  c.file("stuck", "")
  c.status("running=unknown boot=yes")
  H.eq(c.call("off", "demo").code, 1)
end)

T("runit: stops with the verb that waits, and removes a down file", function()
  local c = computer("runit")
  ON.runit(c)
  H.eq(c.call("off", "demo").code, 0)
  has(H.read(c.dir .. "/calls"), "sv stop ")
  c.file("etc/sv/demo/down", "")
  H.eq(c.call("on", "demo").code, 0)
  c.status("running=yes boot=yes")
end)

T("refuses other words, names and computers", function()
  local c = computer("systemd")
  c.file("state", "active enabled")
  for _, words in ipairs({ { "stop", "demo" }, { "on", "../demo" }, { "on", "-x" }, { "on" }, { "on", "demo", "x" } }) do
    H.eq(c.call(table.unpack(words)).code, 2)
  end
  local r = computer("none").call("status", "demo")
  H.eq(r.code, 1)
  has(r.err, "cannot tell what starts services")
end)

T("only the installed copy asks for root", function()
  local c = computer("systemd")
  c.file("state", "active enabled")
  local text = H.read(SOURCE):gsub("/run/systemd/system", c.dir .. "/run/systemd/system")
  H.write(c.dir .. "/tam-service", text)
  local r = c.call("off", "demo")
  H.eq(r.code, 1)
  has(r.err, "refusing to run")
  c.status("running=yes boot=yes")
end)
