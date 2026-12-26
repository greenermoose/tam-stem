--- The two Sudoless Docker commands, with stand-ins for tam-pkexec and the
--- account's groups. They never change a real account.
local H = require("harness")

local T = H.suite("test_sudoless_docker")
local SETUP, REMOVE = "tam-setup-security-sudoless-docker", "tam-remove-security-sudoless-docker"

local function has(text, part) H.ok(text:find(part, 1, true) ~= nil, part .. "\nnot in:\n" .. text) end
local function lacks(text, part) H.ok(text:find(part, 1, true) == nil, part .. "\nin:\n" .. text) end

local function run(name, options)
  local dir = H.tmpdir("stem-docker")
  local bin = dir .. "/bin"
  H.eq(H.run({ "mkdir", "-p", bin }).code, 0)
  local function program(program_name, text)
    H.write(bin .. "/" .. program_name, "#!/bin/bash\n" .. text)
    H.eq(H.run({ "chmod", "755", bin .. "/" .. program_name }).code, 0)
  end
  program(name, (H.read(H.ROOT .. "/src/commands/" .. name .. "/" .. name)
    :gsub("in /usr/sbin /usr/bin;", function() return "in " .. bin .. ";" end)))
  for _, tool in ipairs({ "usermod", "gpasswd" }) do program(tool, "exit 0\n") end
  -- The file "member" means that the account is in the docker group.
  program("tam-pkexec", [==[echo "${1##*/} ${*:2}" >>"$D/calls"
[[ -z ${REFUSE:-} ]] || exit 126
if [[ $1 == */usermod ]]; then touch "$D/member"; else rm "$D/member"; fi
]==])
  program("tam-sudo-docker", '[[ ! -e $D/member ]]\n')
  program("tam-cmd-present", '[[ -z ${NO_DOCKER:-} ]]\n')
  -- Yes to the change, no to the reboot.
  program("tam-prompt", '[[ $2 != Reboot* ]]\n')
  program("sudo", "echo sudo >>\"$D/calls\"\nexit 1\n")
  if options.member then H.write(dir .. "/member", "") end
  local argv = { "env", "-i", "PATH=" .. bin .. ":/usr/bin:/bin", "D=" .. dir }
  for _, item in ipairs(options.env or {}) do argv[#argv + 1] = item end
  argv[#argv + 1] = bin .. "/" .. name
  local r = H.run(argv, { timeout = 10 })
  return { code = r.code, text = r.out .. r.err, member = H.exists(dir .. "/member"),
    calls = H.run({ "cat", dir .. "/calls" }).out }
end
local USER = H.run({ "id", "-un" }).out:gsub("%s+$", "")

T("turns it on and off as root, without sudo", function()
  local r = run(SETUP, {})
  H.eq(r.code, 0, r.text)
  has(r.text, "Sudoless Docker ENABLED")
  H.eq(r.calls, "usermod -aG docker " .. USER .. "\n")
  H.ok(r.member)
  r = run(REMOVE, { member = true })
  H.eq(r.code, 0, r.text)
  has(r.text, "Sudoless Docker DISABLED")
  H.eq(r.calls, "gpasswd -d " .. USER .. " docker\n")
  H.ok(not r.member)
end)

T("a refused password is not called done", function()
  local r = run(SETUP, { env = { "REFUSE=1" } })
  H.eq(r.code, 1, r.text)
  has(r.text, "was not enabled")
  lacks(r.text, "ENABLED")
  r = run(REMOVE, { member = true, env = { "REFUSE=1" } })
  H.eq(r.code, 1, r.text)
  has(r.text, "still enabled")
  lacks(r.text, "DISABLED")
end)

T("without Docker it stops before the warning", function()
  local r = run(SETUP, { env = { "NO_DOCKER=1" } })
  H.eq(r.code, 1, r.text)
  has(r.text, "Docker is not installed. Nothing was changed.")
  lacks(r.text, "WARNING")
  H.eq(r.calls, "")
end)

T("removing works after Docker has gone", function()
  H.eq(run(REMOVE, { member = true, env = { "NO_DOCKER=1" } }).code, 0)
end)
