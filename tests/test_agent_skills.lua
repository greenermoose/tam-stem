--- Agent skill delivery: install, inspect, and crash-diagnosis routing.
local H = require("harness")
local P = require("pydriver")

local ROOT = H.ROOT
local SOURCE = ROOT .. "/src/desktop/skills"
local MANAGE = SOURCE .. "/manage.py"

local T = H.suite("test_agent_skills")

local consts = P.eval(([==[
import importlib.util
spec = importlib.util.spec_from_file_location("agent_skills_consts", "MANAGEPATH")
skills = importlib.util.module_from_spec(spec)
spec.loader.exec_module(skills)
emit({"d": list(skills.DIRECTORIES), "s": list(skills.SKILLS)})
]==]):gsub("MANAGEPATH", MANAGE), { cwd = ROOT })
local DIRECTORIES = consts.d
local SKILLS = consts.s

local S
local function setup()
  local base = H.tmpdir("agent-skills")
  local home = base .. "/home with spaces"
  H.mkdirp(home)
  S = { base = base, home = home, data = home .. "/custom data",
    store = base .. "/immutable-skills" }
  H.run({ "cp", "-r", SOURCE, S.store })
  -- drop any __pycache__ copied with the store (parity with ignore_patterns)
  H.run({ "rm", "-rf", S.store .. "/__pycache__" })
  H.mkdirp(S.data .. "/tamlinux")
  H.symlink(S.store, S.data .. "/tamlinux/skills")
end

local function manage(args, opts)
  local argv = { "python3", "-I", MANAGE }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  return H.run(argv, { timeout = 60 })
end

local function base_args(extra)
  local args = { "--home", S.home, "--data-home", S.data, "--store", S.store }
  if extra then
    args[#args + 1] = "--managed-directory"
    for _, d in ipairs(extra) do args[#args + 1] = d end
  end
  return args
end

local function install(extra)
  local args = { "--install" }
  for _, a in ipairs(base_args(extra)) do args[#args + 1] = a end
  return manage(args)
end

local function check(store, extra)
  local args = { "--check", "--home", S.home, "--data-home", S.data,
    "--store", store or S.store }
  if extra then
    args[#args + 1] = "--managed-directory"
    for _, d in ipairs(extra) do args[#args + 1] = d end
  end
  local r = manage(args)
  return H.json_decode(r.out), r.code
end

local function issues(extra)
  local doc, _ = check(nil, extra)
  return doc.issues
end

local function inodes(dirs)
  local out = {}
  for _, d in ipairs(dirs or DIRECTORIES) do
    local r = H.run({ "stat", "-c", "%d:%i", S.home .. "/" .. d .. "/tamlinux" })
    H.eq(r.code, 0, d)
    out[#out + 1] = (r.out:gsub("%s+$", ""))
  end
  return out
end

T("fresh install custom xdg and idempotence", function()
  setup()
  H.ok(#issues() > 0)
  H.eq(install().code, 0)
  local before = inodes()
  H.eq(install().code, 0)
  H.eq(issues(), {})
  H.eq(inodes(), before)
end)

T("inherited dangling links removed and guard rejects reappearance", function()
  setup()
  for _, directory in ipairs(DIRECTORIES) do
    local root = S.home .. "/" .. directory
    H.mkdirp(root)
    for _, name in ipairs({ "omarchy", "diagnose-crash", "other-inherited" }) do
      H.symlink("/usr/share/omarchy/missing/skills/" .. name, root .. "/" .. name)
    end
  end
  H.eq(install().code, 0)
  H.eq(issues(), {})
  local planted = S.home .. "/.codex/skills/omarchy"
  H.symlink("/usr/share/omarchy/missing", planted)
  local found = false
  for _, issue in ipairs(issues()) do
    if issue:find("Inherited agent skill", 1, true) then found = true end
  end
  H.ok(found)
  H.eq(install().code, 0)
  H.ok(not H.exists(planted) and not H.islink(planted))
  H.eq(issues(), {})
end)

T("personal file directory and foreign link preserved before any changes", function()
  setup()
  for _, kind in ipairs({ "file", "directory", "link" }) do
    local entry = S.home .. "/.hermes/skills/diagnose-crash"
    H.mkdirp(S.home .. "/.hermes/skills")
    if kind == "file" then
      H.write(entry, "personal")
    elseif kind == "directory" then
      H.mkdirp(entry)
    else
      H.symlink(S.base .. "/personal", entry)
    end
    local r = install()
    H.eq(r.code, 1, kind)
    H.contains(r.err, "Preserving personal", kind)
    H.ok(not H.exists(S.home .. "/.agents/skills"), kind)
    if H.isdir(entry) and not H.islink(entry) then
      H.rmtree(entry)
    else
      os.remove(entry)
    end
  end
end)

T("similar prefix is personal", function()
  setup()
  local entry = S.home .. "/.agents/skills/diagnose-crash"
  H.mkdirp(S.home .. "/.agents/skills")
  H.symlink("/usr/share/omarchy-personal/diagnose-crash", entry)
  local r = install()
  H.eq(r.code, 1)
  H.eq(H.readlink(entry), "/usr/share/omarchy-personal/diagnose-crash")
end)

T("shared whole directory manager", function()
  setup()
  local shared = S.base .. "/personal skill collection"
  H.mkdirp(shared)
  for _, agent in ipairs({ ".agents", ".claude" }) do
    H.mkdirp(S.home .. "/" .. agent)
    H.symlink(shared, S.home .. "/" .. agent .. "/skills")
  end
  for _, name in ipairs(SKILLS) do
    H.symlink(S.data .. "/tamlinux/skills/" .. name, shared .. "/" .. name)
  end
  local managed = {}
  for i = 3, #DIRECTORIES do managed[#managed + 1] = DIRECTORIES[i] end
  H.eq(install(managed).code, 0)
  H.eq(issues(), {})
  H.ok(H.islink(S.home .. "/.agents/skills"))
end)

T("missing whole directory link fails before cleanup", function()
  setup()
  local root = S.home .. "/.agents/skills"
  H.mkdirp(root)
  H.symlink("/usr/share/omarchy/missing", root .. "/omarchy")
  local managed = {}
  for i = 2, #DIRECTORIES do managed[#managed + 1] = DIRECTORIES[i] end
  local args = { "--install" }
  for _, a in ipairs(base_args(managed)) do args[#args + 1] = a end
  local r = manage(args)
  H.eq(r.code, 1)
  H.contains(r.err, "Whole-directory manager")
  H.ok(H.islink(root .. "/omarchy"))
end)

T("personal omarchy name fails without removing it", function()
  setup()
  local root = S.home .. "/.codex/skills"
  H.mkdirp(root .. "/omarchy")
  local r = install()
  H.eq(r.code, 1)
  H.contains(r.err, "personal entry named omarchy")
  H.ok(H.isdir(root .. "/omarchy"))
end)

T("removed generation and wrong package detected", function()
  setup()
  H.eq(install().code, 0)
  local alternate = S.base .. "/different-skills"
  H.run({ "cp", "-r", S.store, alternate })
  local doc, code = check(alternate)
  H.eq(code, 1)
  H.ok(#doc.issues > 0)
  os.remove(S.data .. "/tamlinux/skills")
  H.ok(#issues() > 0)
  local args = { "--uninstall" }
  for _, a in ipairs(base_args()) do args[#args + 1] = a end
  H.eq(manage(args).code, 0)
  H.ok(not H.islink(S.home .. "/.codex/skills/tamlinux"))
end)

T("non directory ancestor preserved", function()
  setup()
  H.write(S.home .. "/.pi", "personal")
  local r = install()
  H.eq(r.code, 1)
  H.contains(r.err, "non-directory")
  H.ok(not H.exists(S.home .. "/.agents/skills"))
end)

T("symlink cycle preserved", function()
  setup()
  local root = S.home .. "/.codex/skills"
  H.mkdirp(root)
  H.symlink("tamlinux", root .. "/tamlinux")
  local r = install()
  H.eq(r.code, 1)
  H.contains(r.err, "personal skill")
end)

T("corrupt skill payload fails", function()
  setup()
  os.remove(S.store .. "/diagnose-crash/SKILL.md")
  local r = install()
  H.eq(r.code, 1)
  H.contains(r.err, "selected skill data")
  H.ok(#issues() > 0)
end)

T("cli rejects wrong selected store before changes", function()
  setup()
  local r = manage({ "--install", "--home", S.home, "--data-home", S.data,
    "--store", S.base .. "/wrong-store" })
  H.eq(r.code, 1)
  H.contains(r.err, "selected package")
  H.ok(not H.exists(S.home .. "/.agents"))
end)

T("crash action reads delivered skill and stops if missing", function()
  setup()
  local command = ROOT .. "/src/commands/tam-agent-crash/tam-agent-crash"
  local binaries = S.base .. "/bin"
  H.mkdirp(binaries)
  H.write(binaries .. "/coredumpctl", "#!/bin/sh\nexit 0\n")
  H.write(binaries .. "/tam-agent", '#!/bin/sh\nprintf "%s\\n" "$@"\n')
  H.chmod("755", binaries .. "/coredumpctl")
  H.chmod("755", binaries .. "/tam-agent")
  local env = H.full_env({ HOME = S.home, XDG_DATA_HOME = S.data,
    PATH = binaries .. ":" .. (os.getenv("PATH") or "/usr/bin") })
  local r = H.run({ "bash", command, "123", "test-process" }, { env = env, timeout = 30 })
  H.eq(r.code, 0, r.err)
  H.contains(r.out, S.data .. "/tamlinux/skills/diagnose-crash/SKILL.md")
  os.remove(S.store .. "/diagnose-crash/SKILL.md")
  r = H.run({ "bash", command, "123" }, { env = env, timeout = 30 })
  H.eq(r.code, 1)
  H.contains(r.err, "Install the selected crash-diagnosis skill")
end)
