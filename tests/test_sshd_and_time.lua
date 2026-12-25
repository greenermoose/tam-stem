--- The two SSH commands and tam-update-time, with stand-ins for tam-service,
--- sshd and the firewalls. tests/test_service.lua covers tam-service itself.
local H = require("harness")

local T = H.suite("test_sshd_and_time")
local OFF = "The SSH server is off"
local ON = "The SSH server is running"

local function has(text, part) H.ok(text:find(part, 1, true) ~= nil, part .. "\nnot in:\n" .. text) end
local function lacks(text, part) H.ok(text:find(part, 1, true) == nil, part .. "\nin:\n" .. text) end

-- Runs a copy that finds everything in a new folder. AS_ROOT is its pkexec.
local function run(name, options)
  local dir = options.dir or H.tmpdir("stem-sshd")
  local bin = dir .. "/bin"
  H.eq(H.run({ "mkdir", "-p", bin, dir .. "/home/.ssh", dir .. "/etc" }).code, 0)
  local function program(program_name, text)
    H.write(bin .. "/" .. program_name, text)
    H.eq(H.run({ "chmod", "755", bin .. "/" .. program_name }).code, 0)
  end
  local text = H.read(H.ROOT .. "/src/commands/" .. name .. "/" .. name)
  text = text:gsub("  export PATH=[^\n]+", "  :")
  text = text:gsub('if %(%( EUID == 0 %)%); then\n    "$self"', 'if true; then\n    [[ -z ${REFUSE:-} ]] || return 127\n    "$self"')
  text = text:gsub("%(%( EUID == 0 %)%) || fail", "true || fail")
  text = text:gsub("/etc/ssh/sshd_config%.d", dir .. "/etc"):gsub("/usr/s?bin/sshd", bin .. "/sshd")
  program(name, text)
  program("tam-service", [==[#!/bin/bash
echo "service $*" >>"$LOG/calls"
case $1 in
status) [[ -z ${MISSING:-} ]] || exit 3; echo "${STATE:-running=no boot=no}" ;;
enabled) [[ $2 == "${ENABLED:-}" ]] ;;
*) exit "${SERVICE:-0}" ;;
esac
]==])
  program("sshd", [==[#!/bin/bash
echo "sshd $1" >>"$LOG/calls"
[[ $1 == -T ]] && echo "${EFFECTIVE:-$(cat "$LOG"/etc/*.conf)}"
exit 0
]==])
  program("ssh-keygen", '#!/bin/bash\n[[ $1 != -lf ]] || grep -q ^ssh-\n')
  program("tam-prompt", '#!/bin/bash\necho prompt >>"$LOG/calls"\n')
  program("tam-cmd-present", "#!/bin/bash\nexit 1\n")
  for _, tool in ipairs({ "bash", "cat", "chmod", "dirname", "grep", "id", "install", "mkdir", "readlink", "rm", "touch" }) do
    H.run({ "ln", "-sf", "/usr/bin/" .. tool, bin .. "/" .. tool })
  end
  if options.ufw then program("ufw", '#!/bin/bash\necho "ufw $*" >>"$LOG/calls"\nexit ' .. options.ufw .. "\n") end
  if options.nft then program("nft", "#!/bin/bash\nexit 0\n") end
  local keys = dir .. "/home/.ssh/authorized_keys"
  if options.keys then H.write(keys, "ssh-ed25519 AAAA test\n") end
  local argv = { "env", "-i", "PATH=" .. bin, "HOME=" .. dir .. "/home", "LOG=" .. dir }
  for _, item in ipairs(options.env or {}) do argv[#argv + 1] = item end
  argv[#argv + 1] = bin .. "/" .. name
  for _, item in ipairs(options.args or {}) do argv[#argv + 1] = item end
  local r = H.run(argv, { timeout = 10 })
  return { code = r.code, text = r.out .. r.err, calls = H.run({ "cat", dir .. "/calls" }).out,
    keys = H.run({ "test", "-s", keys }).code == 0,
    config = H.exists(dir .. "/etc/10-tamlinux-hardening.conf") }
end

local function remove(options)
  options.keys = true
  return run("tam-remove-security-sshd", options)
end
local function setup(options)
  options.args = options.args or { "--key=ssh-ed25519 AAAA test" }
  return run("tam-setup-security-sshd", options)
end

T("remove: says the server is off once it is", function()
  local r = remove({})
  H.eq(r.code, 0, r.text)
  has(r.text, OFF)
  has(r.text, "No firewall settings were changed.")
  has(r.calls, "service off sshd")
  H.ok(not r.keys)
end)

T("remove: a server that stays on, or a refused password, changes nothing else", function()
  for _, env in ipairs({ "SERVICE=1", "REFUSE=1" }) do
    local r = remove({ env = { env }, ufw = 0 })
    H.eq(r.code, 1, r.text)
    has(r.text, "The SSH server was not turned off.")
    lacks(r.text, OFF)
    lacks(r.calls, "ufw")
    lacks(r.calls, "prompt")
    H.ok(r.keys, "the keys are gone")
  end
end)

T("remove: says what happened to the firewall", function()
  local r = remove({ ufw = 0 })
  H.eq(r.code, 0, r.text)
  has(r.calls, "ufw --force delete limit 22/tcp")
  r = remove({ ufw = 1 })
  H.eq(r.code, 1, r.text)
  has(r.text, OFF)
  has(r.text, "firewall rule could not be removed")
  r = remove({ ufw = 0, nft = true })
  H.eq(r.code, 0, r.text)
  has(r.text, "The firewall was not changed")
  lacks(r.calls, "ufw")
end)

T("setup: password logins are off before the server starts", function()
  local r = setup({ ufw = 0 })
  H.eq(r.code, 0, r.text)
  has(r.text, ON)
  H.ok(r.keys)
  H.ok(r.config)
  H.ok(r.calls:find("sshd -T\n", 1, true) < r.calls:find("service on sshd\n", 1, true), r.calls)
  lacks(r.calls, "reload sshd")
  has(r.calls, "ufw limit 22/tcp")
end)

T("setup: a running server reads the settings again", function()
  has(setup({ env = { "STATE=running=yes boot=yes" } }).calls, "service on sshd\nservice reload sshd\n")
end)

T("setup: stops before the server starts when something is wrong", function()
  local r = setup({ env = { "EFFECTIVE=passwordauthentication yes" } })
  H.eq(r.code, 1, r.text)
  lacks(r.calls, "service on")
  H.ok(not r.config, "the settings that did not work stay")
  r = setup({ args = { "--key=nonsense" } })
  H.eq(r.code, 1, r.text)
  H.eq(r.calls, "")
  r = setup({ env = { "MISSING=1" } })
  H.eq(r.code, 1, r.text)
  has(r.text, "not installed")
end)

T("setup: a server that did not start, or a refused password, is not called running", function()
  for _, env in ipairs({ "SERVICE=1", "REFUSE=1" }) do
    local r = setup({ env = { env }, ufw = 0 })
    H.eq(r.code, 1, r.text)
    has(r.text, "SSH was not set up.")
    lacks(r.text, ON)
    lacks(r.calls, "ufw")
  end
end)

T("setup: says when the firewall stayed closed", function()
  local r = setup({ ufw = 1 })
  H.eq(r.code, 1, r.text)
  has(r.text, ON)
  has(r.text, "The firewall could not be opened")
end)

T("time: restarts the service this computer uses", function()
  local r = run("tam-update-time", { env = { "ENABLED=chronyd" } })
  H.eq(r.code, 0, r.text)
  has(r.calls, "service restart chronyd\n")
  r = run("tam-update-time", { env = { "ENABLED=ntpd", "SERVICE=1" } })
  H.eq(r.code, 1, r.text)
  lacks(r.text, "The clock is set")
  r = run("tam-update-time", {})
  H.eq(r.code, 1, r.text)
  has(r.text, "No time service starts")
  lacks(r.calls, "restart")
end)
