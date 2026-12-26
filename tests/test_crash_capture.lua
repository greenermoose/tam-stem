--- tam-toggle-crash-capture with stand-ins for systemd, the saved setting and
--- the notices. It never touches the real watcher.
local H = require("harness")

local T = H.suite("test_crash_capture")
local NAME = "tam-toggle-crash-capture"

local function run(options)
  local dir = H.tmpdir("stem-crash")
  local bin = dir .. "/bin"
  H.eq(H.run({ "mkdir", "-p", bin }).code, 0)
  if not options.no_systemd then H.eq(H.run({ "mkdir", "-p", dir .. "/systemd" }).code, 0) end
  local function program(name, text)
    H.write(bin .. "/" .. name, "#!/bin/bash\n" .. text)
    H.eq(H.run({ "chmod", "755", bin .. "/" .. name }).code, 0)
  end
  program(NAME, (H.read(H.ROOT .. "/src/commands/" .. NAME .. "/" .. NAME)
    :gsub("/run/systemd/system", dir .. "/systemd")))
  -- The file "off" is the saved setting; "running" is the watcher.
  program("tam-toggle", 'if [[ -e $D/off ]]; then rm "$D/off"; else touch "$D/off"; fi\n')
  program("tam-toggle-enabled", '[[ -e $D/off ]]\n')
  program("tam-notification-send", 'echo "$3"\n')
  program("systemctl", [==[case $* in
*is-active*) [[ -e $D/running ]] ;;
*start*) [[ -z ${STUCK:-} ]] && touch "$D/running" ;;
*stop*) [[ -z ${STUCK:-} ]] && rm "$D/running" ;;
esac
]==])
  H.write(dir .. (options.on and "/running" or "/off"), "")
  local argv = { "env", "-i", "PATH=" .. bin .. ":/usr/bin:/bin", "D=" .. dir }
  if options.stuck then argv[#argv + 1] = "STUCK=1" end
  argv[#argv + 1] = bin .. "/" .. NAME
  local r = H.run(argv, { timeout = 10 })
  return { code = r.code, out = r.out, err = r.err, off = H.exists(dir .. "/off") }
end

T("turns the notices on and off", function()
  local r = run({ on = true })
  H.eq(r.code, 0, r.err)
  H.eq(r.out, "Crash capture disabled\n")
  r = run({})
  H.eq(r.code, 0, r.err)
  H.eq(r.out, "Crash capture enabled\n")
end)

T("without systemd it says why and keeps the setting", function()
  for _, on in ipairs({ true, false }) do
    local r = run({ no_systemd = true, on = on })
    H.eq(r.code, 1)
    H.eq(r.out, "")
    H.eq(r.err, "Crash notices need systemd, which does not run on this system. Nothing was changed.\n")
    H.eq(r.off, not on)
  end
end)

T("a watcher that does not follow is not called on or off", function()
  local r = run({ stuck = true })
  H.eq(r.code, 1)
  H.eq(r.out, "Crash capture did not start\n")
  r = run({ on = true, stuck = true })
  H.eq(r.code, 1)
  H.eq(r.out, "Crash capture is still on\n")
end)
