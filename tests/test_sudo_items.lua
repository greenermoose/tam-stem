--- tam-sudo-passwordless and the start of tam-setup-security-fido2, with a
--- stand-in for sudo that keeps the rule in a new folder.
local H = require("harness")

local T = H.suite("test_sudo_items")

local function has(text, part) H.ok(text:find(part, 1, true) ~= nil, part .. "\nnot in:\n" .. text) end
local function lacks(text, part) H.ok(text:find(part, 1, true) == nil, part .. "\nin:\n" .. text) end

local function run(name, options)
  local dir = H.tmpdir("stem-sudo")
  local bin = dir .. "/bin"
  H.eq(H.run({ "mkdir", "-p", bin, dir .. "/sudoers" }).code, 0)
  local function program(program_name, text)
    H.write(bin .. "/" .. program_name, "#!/bin/bash\n" .. text)
    H.eq(H.run({ "chmod", "755", bin .. "/" .. program_name }).code, 0)
  end
  program(name, (H.read(H.ROOT .. "/src/commands/" .. name .. "/" .. name)
    :gsub("/etc/sudoers%.d", dir .. "/sudoers")))
  -- FAIL names the one command that does not work as root.
  program("sudo", 'echo "$1" >>"$D/calls"\n[[ $1 != "${FAIL:-}" ]] || exit 1\nexec "$@"\n')
  program("tam-cmd-present", '[[ " $MISSING " != *" $1 "* ]]\n')
  program("tam-prompt", "exit 0\n")
  program("tam-pkg-add", 'echo tam-pkg-add >>"$D/calls"\nexit 1\n')
  program("systemd-run", 'exit "${TIMER:-0}"\n')
  program("systemctl", "[[ -z ${ACTIVE:-} ]] && exit 1; exit 0\n")
  local id = H.run({ "id", "-un" }).out:gsub("%s+$", "")
  local rule = dir .. "/sudoers/99-tamlinux-nopasswd-" .. id
  if options.rule then H.write(rule, "rule\n") end
  local argv = { "env", "-i", "PATH=" .. bin .. ":/usr/bin:/bin", "D=" .. dir }
  for _, item in ipairs(options.env or {}) do argv[#argv + 1] = item end
  argv[#argv + 1] = bin .. "/" .. name
  local r = H.run(argv, { timeout = 10 })
  return { code = r.code, text = r.out .. r.err, rule = H.exists(rule),
    calls = H.run({ "cat", dir .. "/calls" }).out }
end
local function toggle(options) return run("tam-sudo-passwordless", options) end

T("stops at once where a program is missing", function()
  for _, case in ipairs({ { "tam-sudo-passwordless", "sudo" }, { "tam-sudo-passwordless", "systemd-run" },
    { "tam-setup-security-fido2", "sudo" }, { "tam-setup-security-fido2", "pacman" } }) do
    local r = run(case[1], { env = { "MISSING=" .. case[2] } })
    H.eq(r.code, 1, r.text)
    has(r.text, "needs " .. case[2] .. ", which this system does not have. Nothing was changed.")
    lacks(r.text, "CRITICAL")
    H.eq(r.calls, "")
  end
end)

T("a refused password changes nothing and claims nothing", function()
  for _, rule in ipairs({ true, false }) do
    local r = toggle({ rule = rule, env = { "FAIL=true", "ACTIVE=1" } })
    H.eq(r.code, 1, r.text)
    has(r.text, "sudo refused, so nothing was changed.")
    lacks(r.text, "ABLED")
    lacks(r.text, "CRITICAL")
    H.eq(r.rule, rule)
  end
end)

T("turns it on and off", function()
  local r = toggle({})
  H.eq(r.code, 0, r.text)
  has(r.text, "has been ENABLED")
  H.ok(r.rule)
  r = toggle({ rule = true, env = { "ACTIVE=1" } })
  H.eq(r.code, 0, r.text)
  has(r.text, "has been DISABLED")
  H.ok(not r.rule)
end)

T("a rule that stays is not called disabled", function()
  local r = toggle({ rule = true, env = { "ACTIVE=1", "FAIL=rm" } })
  H.eq(r.code, 1, r.text)
  has(r.text, "still on")
  lacks(r.text, "DISABLED")
end)

T("a rule that was not written is not called enabled", function()
  local r = toggle({ env = { "FAIL=install" } })
  H.eq(r.code, 1, r.text)
  has(r.text, "could not be enabled")
  lacks(r.text, "has been ENABLED")
end)

T("no timer means no rule, and only a rule that stays is critical", function()
  local r = toggle({ env = { "TIMER=1" } })
  H.eq(r.code, 1, r.text)
  has(r.text, "Revoking access now")
  lacks(r.text, "CRITICAL")
  H.ok(not r.rule)
  r = toggle({ env = { "TIMER=1", "FAIL=rm" } })
  has(r.text, "CRITICAL")
  H.ok(r.rule)
end)
