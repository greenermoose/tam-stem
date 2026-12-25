--- tam-remove-security-sshd with stand-ins for systemctl, sudo and the
--- firewalls. It never reaches the real SSH server.
local H = require("harness")

local SOURCE = H.ROOT .. "/src/commands/tam-remove-security-sshd/tam-remove-security-sshd"
local T = H.suite("test_remove_sshd")
local OFF = "The SSH server is off"

-- service and socket hold "LoadState ActiveState UnitFileState".
local SYSTEMCTL = [=[#!/bin/bash
echo "systemctl $*" >>"$LOG/calls"
case $1 in
show)
  [[ ! -e $LOG/no-systemd ]] || exit 1
  read -r load active file <"$LOG/${3#sshd.}"
  printf 'LoadState=%s\nActiveState=%s\nUnitFileState=%s\n' "$load" "$active" "$file" ;;
disable)
  shift 2
  for unit; do
    after=$LOG/after-${unit#sshd.}
    if [[ -e $after ]]; then cp "$after" "$LOG/${unit#sshd.}"; else echo "loaded inactive disabled" >"$LOG/${unit#sshd.}"; fi
  done
  exit "${DISABLE:-0}" ;;
is-active) [[ -n ${NFT:-} ]] ;;
esac
]=]

local function run(options)
  local dir = H.tmpdir("stem-sshd")
  local function program(name, text)
    H.write(dir .. "/bin/" .. name, text)
    H.eq(H.run({ "chmod", "755", dir .. "/bin/" .. name }).code, 0)
  end
  H.eq(H.run({ "mkdir", "-p", dir .. "/bin", dir .. "/home/.ssh" }).code, 0)
  for _, name in ipairs({ "bash", "grep", "cp", "rm" }) do
    H.eq(H.run({ "ln", "-s", "/usr/bin/" .. name, dir .. "/bin/" .. name }).code, 0)
  end
  H.write(dir .. "/service", (options.service or "loaded active enabled") .. "\n")
  H.write(dir .. "/socket", (options.socket or "not-found inactive") .. "\n")
  for name, text in pairs(options.files or {}) do H.write(dir .. "/" .. name, text .. "\n") end
  H.write(dir .. "/home/.ssh/authorized_keys", "ssh-ed25519 AAAA test\n")
  program("systemctl", SYSTEMCTL)
  program("sudo", '#!/bin/bash\n[[ -z ${NO_SUDO:-} ]] || { echo "sudo: refused" >&2; exit 1; }\nexec "$@"\n')
  program("ufw", '#!/bin/bash\necho "ufw $*" >>"$LOG/calls"\nexit "${UFW:-0}"\n')
  program("nft", "#!/bin/bash\nexit 0\n")
  program("tam-prompt", '#!/bin/bash\necho "prompt" >>"$LOG/calls"\nexit 0\n')
  program("tam-cmd-present", '#!/bin/bash\n[[ " ${PRESENT:-} " == *" $1 "* ]]\n')
  local argv = { "env", "-i", "PATH=" .. dir .. "/bin", "HOME=" .. dir .. "/home", "LOG=" .. dir }
  for _, item in ipairs(options.env or {}) do argv[#argv + 1] = item end
  argv[#argv + 1] = "/usr/bin/bash"
  argv[#argv + 1] = SOURCE
  local r = H.run(argv, { timeout = 10 })
  local calls = H.run({ "cat", dir .. "/calls" }).out
  return { code = r.code, text = r.out .. r.err, calls = calls,
    keys = H.run({ "test", "-e", dir .. "/home/.ssh/authorized_keys" }).code == 0 }
end

local function has(text, part) H.ok(text:find(part, 1, true) ~= nil, part .. "\nnot in:\n" .. text) end
local function lacks(text, part) H.ok(text:find(part, 1, true) == nil, part .. "\nin:\n" .. text) end

-- Nothing else may change while the server is still on.
local function refused(r, reason)
  H.eq(r.code, 1, r.text)
  has(r.text, reason)
  lacks(r.text, OFF)
  lacks(r.calls, "ufw")
  lacks(r.calls, "prompt")
  H.ok(r.keys, "the keys are gone")
end

T("says the server is off once systemd says so", function()
  local r = run({})
  H.eq(r.code, 0, r.text)
  has(r.text, OFF)
  has(r.text, "No firewall settings were changed.")
  has(r.calls, "systemctl disable --now sshd.service\n")
  H.ok(not r.keys)
end)

T("a refused password is shown and not called success", function()
  local r = run({ env = { "NO_SUDO=1", "PRESENT=ufw" } })
  refused(r, "The SSH server is still running.")
  has(r.text, "sudo: refused")
end)

T("a server that keeps running is not called off", function()
  refused(run({ files = { ["after-service"] = "loaded active disabled" } }), "still running")
  refused(run({ files = { ["after-service"] = "loaded activating disabled" } }), "still running")
end)

T("a server that starts at boot is not called off", function()
  refused(run({ env = { "DISABLE=1" }, files = { ["after-service"] = "loaded inactive enabled" } }),
    "will start again with the computer")
end)

T("no answer from systemd changes nothing", function()
  local r = run({ files = { ["no-systemd"] = "" }, env = { "PRESENT=ufw" } })
  refused(r, "nothing was changed")
  lacks(r.calls, "disable")
end)

T("a listening socket is turned off too", function()
  local r = run({ socket = "loaded active enabled" })
  H.eq(r.code, 0, r.text)
  has(r.calls, "disable --now sshd.service sshd.socket\n")
  refused(run({ socket = "loaded active enabled", files = { ["after-socket"] = "loaded active disabled" } }),
    "still running")
end)

T("without an SSH server there is nothing to stop", function()
  local r = run({ service = "not-found inactive" })
  H.eq(r.code, 0, r.text)
  has(r.text, OFF)
  lacks(r.calls, "disable")
end)

T("says what happened to the firewall", function()
  local r = run({ env = { "PRESENT=ufw" } })
  H.eq(r.code, 0, r.text)
  has(r.text, "UFW firewall rule is removed")
  r = run({ env = { "PRESENT=ufw", "UFW=1" } })
  H.eq(r.code, 1, r.text)
  has(r.text, OFF)
  has(r.text, "UFW firewall rule could not be removed")
  r = run({ env = { "PRESENT=nft ufw", "NFT=1" } })
  H.eq(r.code, 0, r.text)
  has(r.text, "The firewall was not changed")
  lacks(r.calls, "ufw")
end)
