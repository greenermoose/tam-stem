--- Tests for tests/check-all, run against a small throwaway repository.
local H = require("harness")

local ROOT = H.ROOT
local SCRIPT = ROOT .. "/tests/check-all"

local T = H.suite("test_check_all")

local PASSING = [==[
local H = require("harness")
local T = H.suite("passing")
T("ok", function() H.eq(1, 1) end)
]==]
local SKIPPING = [==[
local H = require("harness")
local T = H.suite("skipping")
T("skip", function() H.skip("no such device") end)
]==]
local FAILING = [==[
local H = require("harness")
local T = H.suite("failing")
T("no", function() error("broken") end)
]==]
local SESSION_CHECK = [==[
local H = require("harness")
local T = H.suite("session")
T("clean", function() H.is_nil(os.getenv("TAMLINUX_BIN")) end)
]==]

local function repository(root, tests, dirty)
  H.mkdirp(root .. "/tests")
  H.run({ "cp", SCRIPT, root .. "/tests/check-all" })
  H.run({ "cp", ROOT .. "/tests/run.lua", root .. "/tests/run.lua" })
  H.run({ "cp", "-r", ROOT .. "/tests/lua", root .. "/tests/lua" })
  for name, text in pairs(tests) do
    H.write(root .. "/tests/" .. name, text)
  end
  H.mkdirp(root .. "/src/commands/tam-sample")
  H.write(root .. "/src/commands/tam-sample/Makefile", "check:\n\t@true\n")
  local function git(...)
    local argv = { "git", "-C", root }
    for _, a in ipairs({ ... }) do argv[#argv + 1] = a end
    local r = H.run(argv, { timeout = 30 })
    H.eq(r.code, 0, r.err)
  end
  git("init", "-q")
  git("add", ".")
  git("-c", "user.name=test", "-c", "user.email=test@example.invalid",
    "commit", "-q", "-m", "fixture")
  for name, text in pairs(dirty or {}) do
    H.write(root .. "/tests/" .. name, text)
  end
  return root
end

local function run_repo(root, args, env)
  local report = root .. "/../report.json"
  local argv = { "python3", root .. "/tests/check-all", "--report", report }
  for _, a in ipairs(args or {}) do argv[#argv + 1] = a end
  local r = H.run(argv, { env = H.full_env(env), timeout = 120 })
  local reported = nil
  if H.isfile(report) then reported = H.json_decode(H.read(report)) end
  return r, reported
end

local P = require("pydriver")

local function check_all_fn(body, args)
  local pre = [==[
import importlib.machinery, importlib.util, json
loader = importlib.machinery.SourceFileLoader("check_all", "SCRIPTPATH")
spec = importlib.util.spec_from_loader(loader.name, loader)
check_all = importlib.util.module_from_spec(spec)
loader.exec_module(check_all)
prog = json.loads(sys.stdin.read() or "{}")
if isinstance(prog, list):
    prog = {}
]==]
  local script = pre:gsub("SCRIPTPATH", SCRIPT) .. "\nimport sys\n" .. body
  return P.eval(script, { cwd = ROOT, input = H.json_encode(args or {}) })
end

T("session variables are removed and the rest kept", function()
  local out = check_all_fn([==[
env = check_all.clean_environment({
    "HOME": "/home/alex", "PATH": "/usr/bin", "PKG_CONFIG_PATH": "/dev/lib",
    "XDG_RUNTIME_DIR": "/run/user/1", "TAMLINUX_BIN": "x",
    "HYPRLAND_INSTANCE_SIGNATURE": "x", "WAYLAND_DISPLAY": "x", "DISPLAY": "x",
    "QT_QPA_PLATFORM": "x", "XDG_CURRENT_DESKTOP": "x", "XDG_SESSION_ID": "x"})
emit({"keys": sorted(env.keys())})
]==])
  H.eq(out.keys, { "HOME", "PATH", "PKG_CONFIG_PATH", "XDG_RUNTIME_DIR" })
end)

T("opt in proofs need the flag", function()
  local out = check_all_fn([==[
emit({"plain": check_all.clean_environment({}).get("TAMLINUX_GTK_PROOF"),
      "proofs": check_all.clean_environment({}, True)})
]==])
  H.is_nil(out.plain)
  H.eq(out.proofs.TAMLINUX_GTK_PROOF, "1")
  H.eq(out.proofs.TAMLINUX_DCONF_PROOF, "1")
end)

T("reasons come from verbose output", function()
  local out = check_all_fn([==[
output = "test_a (x.T.test_a) ... skipped 'no such device'\nOK (skipped=1)\n"
emit({"one": check_all.parse_skips(output),
      "two": check_all.parse_skips("OK (skipped=2)\n")})
]==])
  H.eq(out.one, { "no such device" })
  H.eq(out.two, { "reason not shown", "reason not shown" })
end)

local S
local function setup()
  S = { base = H.tmpdir("check-all-fixture") }
end

T("passing suite reports units and skip reasons", function()
  setup()
  local repo = repository(S.base .. "/repo",
    { ["test_a.lua"] = PASSING, ["test_b.lua"] = SKIPPING })
  local done, report = run_repo(repo)
  H.eq(done.code, 0, done.out .. done.err)
  local kinds = {}
  for _, u in ipairs(report.units) do kinds[#kinds + 1] = { u.kind, u.name } end
  H.eq(kinds, { { "desktop", "test_a" }, { "desktop", "test_b" },
    { "command", "tam-sample" } })
  H.contains(done.out, "1 in test_b: no such device")
  H.contains(done.out, "PASSED")
end)

T("failure is named and stops with status one", function()
  setup()
  local repo = repository(S.base .. "/repo", { ["test_a.lua"] = FAILING })
  local done, report = run_repo(repo)
  H.eq(done.code, 1)
  H.eq(report.passed, false)
  H.contains(done.out, "FAILED desktop test_a")
  H.contains(done.out, "NOT PASSED")
end)

T("uncommitted edits are not tested", function()
  setup()
  local repo = repository(S.base .. "/repo", { ["test_a.lua"] = PASSING },
    { ["test_a.lua"] = FAILING })
  local done = run_repo(repo)
  H.eq(done.code, 0, done.out)
end)

T("units do not see session variables", function()
  setup()
  local repo = repository(S.base .. "/repo", { ["test_a.lua"] = SESSION_CHECK })
  local done = run_repo(repo, nil, { TAMLINUX_BIN = "/real/bin" })
  H.eq(done.code, 0, done.out)
end)

T("unknown revision cannot start", function()
  setup()
  local repo = repository(S.base .. "/repo", { ["test_a.lua"] = PASSING })
  local done, report = run_repo(repo, { "--rev", "no-such-revision" })
  H.eq(done.code, 2)
  H.is_nil(report)
end)

T("runtime dir is isolated and leaked grandchildren do not hang", function()
  setup()
  local probe = [==[
local H = require("harness")
local T = H.suite("iso")
T("isolated", function()
  H.ne(os.getenv("XDG_RUNTIME_DIR"), "/run/user/live-caller")
  local p = io.popen("sleep 60 & echo $!")
  p:read("*l")
  p:close()
end)
]==]
  local repo = repository(S.base .. "/repo", { ["test_a.lua"] = probe })
  local done, report = run_repo(repo, nil, { XDG_RUNTIME_DIR = "/run/user/live-caller" })
  H.eq(done.code, 0, done.out .. done.err)
  H.eq(report.passed, true)
end)
