--- Exercise actual native conversion and later-write recovery in isolated roots.
local H = require("harness")

local ROOT = H.ROOT
local HOME = os.getenv("HOME") or ""
package.path = ROOT .. "/../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local SUBJECT = ROOT .. "/src/desktop/native/defaults/convert.lua"

local function load_convert()
  local src = assert(H.read(SUBJECT))
  src = src:gsub("^#![^\n]*\n", "\n")
  local chunk, err = loadstring(src, "@" .. SUBJECT)
  assert(chunk, err)
  return chunk("__tam_native_defaults_convert_module__")
end

local c = load_convert()

local T = H.suite("test_native_conversion")

local function conv(op, root, ckpt, extra)
  local ok, res
  if op == "apply" then
    ok, res = pcall(c.apply, root, ckpt, extra and extra.stop_after or nil)
  elseif op == "restore" then
    ok, res = pcall(c.restore, root, ckpt)
  elseif op == "plan" then
    ok, res = pcall(c.plan, root)
  end
  if ok then
    return { ok = true, result = res }
  end
  local msg = tostring(res)
  local err_kind = msg:find("InterruptedError:", 1, true) and "InterruptedError" or "ValueError"
  return { ok = false, error = err_kind, message = msg }
end

local consts = { arch_hosts = c.ARCH_HOSTS, docker = c.DOCKER }

local S
local function setup()
  local tmp = H.tmpdir("convert")
  S = { root = tmp .. "/root", checkpoint = tmp .. "/state/checkpoint" }
  H.mkdirp(S.root .. "/etc")
end

local function write(p, text, mode)
  local target = S.root .. "/etc/" .. p
  H.mkdirp(target:match("^(.*)/[^/]*$"))
  H.write(target, text)
  if mode then H.chmod(mode, target) end
  return target
end

T("fresh pairs and later write rollback", function()
  setup()
  write("security/faillock.conf", "# Arch default\n# deny = 3\n")
  write("nsswitch.conf", "passwd: files systemd\nhosts: " .. consts.arch_hosts[1] .. "\n")
  local original = H.read(S.root .. "/etc/nsswitch.conf")
  local r = conv("apply", S.root, S.checkpoint)
  H.eq(r.ok, true, r.message)
  H.eq(r.result.skipped, { "cups/cups-files.conf" })
  H.contains(H.read(S.root .. "/etc/security/faillock.conf"), "deny = 10")
  H.eq(H.json_decode(H.read(S.root .. "/etc/docker/daemon.json")), consts.docker)
  H.eq(H.stat_mode(S.root .. "/etc/sudoers.d/70-tamlinux-passwd-tries"), "440")
  write("docker/daemon.json", '{"later": true}\n', "640")
  r = conv("restore", S.root, S.checkpoint)
  H.eq(r.ok, true, r.message)
  H.eq(r.result.status, "restored")
  H.eq(H.read(S.root .. "/etc/nsswitch.conf"), original)
  H.ok(not H.exists(S.root .. "/etc/docker/daemon.json"))
  local records = {}
  for _, p in ipairs(H.find(S.checkpoint .. "/new-writes", "*.json")) do
    records[#records + 1] = H.json_decode(H.read(p))
  end
  H.eq(#records, 1)
  local entry = records[1].files[S.root .. "/etc/docker/daemon.json"]
  H.eq(H.read(S.checkpoint .. "/blobs/" .. entry.blob), '{"later": true}\n')
  H.eq(entry.mode, 416)
  r = conv("apply", S.root, S.checkpoint)
  H.eq(r.ok, false)
  H.eq(r.error, "ValueError")
end)

T("existing values modes and unrelated settings survive", function()
  setup()
  write("security/faillock.conf", "# private policy comment\ndeny = 10\nunlock_time = 900\n", "640")
  write("cups/cups-files.conf",
    "User 209\nGroup 209\nSystemGroup cups-browsed sys root\nPeerCred on\n", "640")
  local docker = {}
  for k, v in pairs(consts.docker) do docker[k] = v end
  docker["live-restore"] = true
  write("docker/daemon.json", H.json_encode(docker))
  write("nsswitch.conf", "passwd: files systemd\nhosts: " .. consts.arch_hosts[1] .. "\n")
  local originals = {}
  for _, p in ipairs({ "security/faillock.conf", "cups/cups-files.conf", "docker/daemon.json" }) do
    originals[p] = H.read(S.root .. "/etc/" .. p)
  end
  H.eq(conv("apply", S.root, S.checkpoint).ok, true)
  H.eq(conv("apply", S.root, S.checkpoint).ok, true)
  H.eq(H.json_decode(H.read(S.root .. "/etc/docker/daemon.json"))["live-restore"], true)
  H.eq(H.stat_mode(S.root .. "/etc/cups/cups-files.conf"), "640")
  H.eq(conv("restore", S.root, S.checkpoint).ok, true)
  for p, data in pairs(originals) do
    H.eq(H.read(S.root .. "/etc/" .. p), data, p)
  end
end)

T("conflicts are checked before any write", function()
  setup()
  write("security/faillock.conf", "# Arch default\n# deny = 3\n")
  write("nsswitch.conf", "passwd: files systemd\nhosts: " .. consts.arch_hosts[1] .. "\n")
  for _, item in ipairs({
    { "docker/daemon.json", '{"dns":["8.8.8.8"]}' },
    { "sudoers.d/70-tamlinux-passwd-tries", "Defaults passwd_tries=2\n" },
    { "cups/cups-files.conf", "User administrator\n" },
  }) do
    local target = write(item[1], item[2])
    local r = conv("apply", S.root, S.checkpoint)
    H.eq(r.ok, false, item[1])
    H.eq(r.error, "ValueError", item[1])
    H.ok(not H.exists(S.checkpoint), item[1])
    H.not_contains(H.read(S.root .. "/etc/security/faillock.conf"), "deny = 10", item[1])
    os.remove(target)
  end
end)

T("arch cups default is hardened and original restores", function()
  setup()
  write("security/faillock.conf", "# Arch default\n# deny = 3\n")
  write("nsswitch.conf", "passwd: files systemd\nhosts: " .. consts.arch_hosts[1] .. "\n")
  local original = "User 209\nGroup 209\nSystemGroup sys root wheel\nPeerCred on\n"
  local target = write("cups/cups-files.conf", original, "640")
  H.eq(conv("apply", S.root, S.checkpoint).ok, true)
  H.contains(H.read(target), "SystemGroup sys root\n")
  H.not_contains(H.read(target), "wheel")
  H.eq(conv("restore", S.root, S.checkpoint).ok, true)
  H.eq(H.read(target), original)
end)

T("interruption retry and changed destination refusal", function()
  setup()
  write("security/faillock.conf", "# Arch default\n# deny = 3\n")
  write("nsswitch.conf", "passwd: files systemd\nhosts: " .. consts.arch_hosts[1] .. "\n")
  local r = conv("apply", S.root, S.checkpoint, { stop_after = 2 })
  H.eq(r.ok, false)
  H.eq(r.error, "InterruptedError")
  local original_checkpoint = H.read(S.checkpoint .. "/checkpoint.json")
  write("nsswitch.conf", "hosts: files dns # later edit\n")
  r = conv("apply", S.root, S.checkpoint)
  H.eq(r.ok, false)
  H.eq(r.error, "ValueError")
  H.match(r.message, "changed since checkpoint")
  H.eq(conv("restore", S.root, S.checkpoint).ok, true)
  local second = S.root .. "/state/second"
  r = conv("apply", S.root, second, { stop_after = 1 })
  H.eq(r.ok, false)
  H.eq(r.error, "InterruptedError")
  H.eq(conv("apply", S.root, second).ok, true)
  H.eq(conv("restore", S.root, second).ok, true)
  H.eq(H.json_decode(original_checkpoint).status, "preserved")
end)

T("redirected file and parent refuse", function()
  setup()
  write("security/faillock.conf", "# Arch default\n# deny = 3\n")
  write("nsswitch.conf", "passwd: files systemd\nhosts: " .. consts.arch_hosts[1] .. "\n")
  local target = S.root .. "/etc/security/faillock.conf"
  os.remove(target)
  H.symlink("/etc/security/faillock.conf", target)
  H.eq(conv("plan", S.root).ok, false)
  os.remove(target)
  H.eq(H.run({ "rmdir", "--", target:match("^(.*)/[^/]*$") }).code, 0)
  H.symlink(S.root .. "/elsewhere", target:match("^(.*)/[^/]*$"))
  H.eq(conv("plan", S.root).ok, false)
end)
