--- Exercise actual native conversion and later-write recovery in isolated roots.
local H = require("harness")
local P = require("pydriver")

local ROOT = H.ROOT
local SUBJECT = ROOT .. "/src/desktop/native/defaults/convert.py"

local T = H.suite("test_native_conversion")

local PRE = ([==[
import importlib.util, json, os, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("native_defaults_conversion", "SUBJECTPATH")
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)
def emit(v):
    sys.stdout.write("__EMIT__" + json.dumps(v, default=str) + "\n")
    sys.stdout.flush()
]==]):gsub("SUBJECTPATH", SUBJECT)

local function conv(op, root, ckpt, extra)
  local env = { ROOTDIR = root, CKPTDIR = ckpt or "", CONV_OP = op }
  if extra and extra.stop_after then env.STOP_AFTER = tostring(extra.stop_after) end
  return P.eval(PRE .. [==[
def emit(v):
    sys.stdout.write("__EMIT__" + json.dumps(v, default=str) + "\n")
    sys.stdout.flush()
root = Path(os.environ["ROOTDIR"])
ckpt_raw = os.environ.get("CKPTDIR", "")
ckpt = Path(ckpt_raw) if ckpt_raw else None
kw = {}
if os.environ.get("STOP_AFTER"):
    kw["stop_after"] = int(os.environ["STOP_AFTER"])
op = os.environ["CONV_OP"]
try:
    if op == "apply":
        result = c.apply(root, ckpt, **kw)
    elif op == "restore":
        result = c.restore(root, ckpt)
    elif op == "plan":
        result = c.plan(root)
    emit({"ok": True, "result": result})
except (ValueError, InterruptedError, OSError) as error:
    emit({"ok": False, "error": type(error).__name__, "message": str(error)})
]==], { env = env, cwd = ROOT })
end

local consts = P.eval(PRE .. [==[
emit({"arch_hosts": c.ARCH_HOSTS, "docker": c.DOCKER})
]==], { cwd = ROOT })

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
  for _, c in ipairs({
    { "docker/daemon.json", '{"dns":["8.8.8.8"]}' },
    { "sudoers.d/70-tamlinux-passwd-tries", "Defaults passwd_tries=2\n" },
    { "cups/cups-files.conf", "User administrator\n" },
  }) do
    local target = write(c[1], c[2])
    local r = conv("apply", S.root, S.checkpoint)
    H.eq(r.ok, false, c[1])
    H.eq(r.error, "ValueError", c[1])
    H.ok(not H.exists(S.checkpoint), c[1])
    H.not_contains(H.read(S.root .. "/etc/security/faillock.conf"), "deny = 10", c[1])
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
  -- A new transaction can now be interrupted and resumed without replacing originals.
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
