--- tam-workshop: designs, display roles, the control panel and what it saves.
--- A stand-in for tam-workshop-showcase records what it is asked to do.
local H = require("harness")
local proc = require("tam.proc")

local ROOT = H.ROOT
local BIN = os.getenv("TAM_WORKSHOP_TEST_BIN")
  or (ROOT .. "/src/commands/tam-workshop/build/tam-workshop")

local T = H.suite("test_workshop")

if os.getenv("TAM_WORKSHOP_TEST_BIN") == nil and not H.isfile(BIN) then
  local args = { "make", "-C", ROOT .. "/src/commands/tam-workshop", "all" }
  local prefix = os.getenv("LIBTAM_PREFIX")
  if prefix then args[#args + 1] = "LIBTAM_PREFIX=" .. prefix end
  local r = H.run(args, { timeout = 60 })
  if r.code ~= 0 then error("Cannot build tam-workshop:\n" .. r.out .. r.err) end
end

local function design(dir, name)
  H.mkdirp(dir)
  H.write(dir .. "/design.json",
    H.json_encode({ name = name, about = "About " .. name, try = { "Look at it" } }))
end

local function setup(displays)
  local home = H.tmpdir("workshop-")
  local f = { home = home, log = home .. "/log", dock = home .. "/ws/dock" }
  design(f.dock .. "/today", "Today")
  design(f.dock .. "/quiet", "Quiet")
  design(f.dock .. "/also", "Also")
  H.write(f.dock .. "/workshop.json", H.json_encode({ title = "The dock",
    kind = "graphical", about = "", designs = { "today", "quiet" } }))
  H.write(f.log, "")
  local helper = home .. "/showcase"
  H.write(helper, "#!/bin/sh\n"
    .. "[ \"$1\" = displays ] && { printf '" .. displays .. "'; exit 0; }\n"
    .. "echo \"$*\" >> \"$LOG\"\n"
    .. "case $* in *also) echo 'the dock did not start' >&2; exit 1;; esac\n")
  H.chmod("755", helper)
  f.env = { HOME = home, PATH = "/usr/bin:/bin", TERM = "xterm-256color",
    LANG = "C.UTF-8", LOG = f.log, TAM_WORKSHOP_PATH = home .. "/ws",
    TAM_WORKSHOP_SHOWCASE = helper, TAM_PANE_SOCKET = "test",
    XDG_RUNTIME_DIR = home }
  f.state = home .. "/.local/state/tamlinux/workshop/state.json"
  return f
end

local function run(f, ...)
  return H.run({ BIN, ... }, { env = f.env, timeout = 10 })
end

local function logged(f, line)
  return H.wait_for(function()
    return ("\n" .. H.read(f.log)):find("\n" .. line .. "\n", 1, true) ~= nil
  end, H.now() + 5, "not asked to: " .. line .. "\n" .. H.read(f.log))
end

local function panel(f)
  return proc.pty_spawn({ BIN, "panel" }, { env = f.env, rows = 24, cols = 90 })
end

local function quit(pty)
  pty:write("q")
  H.eq(pty:close(5), 0)
end

-- Only changed cells are written, so look for one new word.
local function screen_has(pty, text)
  local seen = ""
  H.wait_for(function()
    seen = seen .. (pty:read_available(0.2, 0.05) or "")
    return seen:find(text, 1, true) ~= nil
  end, H.now() + 5, "not on the screen: " .. text)
end

T("list keeps the given order and puts other designs after it", function()
  local r = run(setup("A\\n"), "list")
  H.eq(r.code, 0, r.err)
  H.eq(r.out, "dock\tgraphical\tThe dock\ndock/today\tToday\ndock/quiet\tQuiet\n"
    .. "dock/also\tAlso\n")
end)

T("check says what is wrong", function()
  local f = setup("A\\n")
  H.write(f.dock .. "/quiet/design.json", "{")
  local r = run(f, "check", f.dock)
  H.eq(r.code, 1)
  H.contains(r.err, "quiet/design.json is not a JSON object")
  H.write(f.dock .. "/quiet/design.json", H.json_encode({ name = "Quiet" }))
  H.contains(run(f, "check", f.dock).err, "needs a name and an about")
  design(f.dock .. "/Bad Name", "Bad")
  design(f.dock .. "/quiet", "Quiet")
  H.contains(run(f, "check", f.dock).err, "lower-case")
end)

T("opening uses the left display for the panel and returns to the right", function()
  local f = setup("L\\nC\\nR\\n")
  local r = run(f)
  H.eq(r.code, 0, r.err)
  H.contains(H.read(f.log), "open --display L --return R -- " .. BIN .. " panel")
end)

T("two displays leave the showcase one of its own", function()
  local f = setup("L\\nR\\n")
  H.eq(run(f).code, 0)
  H.contains(H.read(f.log), "open --display L --return L")
  local pty = panel(f)
  logged(f, "show --display R " .. f.dock .. "/today")
  quit(pty)
  logged(f, "stop")
end)

T("keys show, choose and note designs, and the choices last", function()
  local f = setup("L\\nC\\nR\\n")
  local pty = panel(f)
  logged(f, "show --display C " .. f.dock .. "/today")
  pty:write("n")
  logged(f, "show --display C " .. f.dock .. "/quiet")
  pty:write("c")
  screen_has(pty, "chose")
  pty:write("aToo small\r")
  H.wait_for(function() return H.read(f.state):find("Too small", 1, true) end,
    H.now() + 5, "note not saved")
  quit(pty)
  logged(f, "stop")
  local r = run(f, "picks")
  H.eq(r.out, "dock/quiet\tchosen\ndock/quiet\tnote\tToo small\n")
end)

T("a display given to another part changes places with it", function()
  local f = setup("L\\nC\\nR\\n")
  local pty = panel(f)
  logged(f, "show --display C " .. f.dock .. "/today")
  pty:write("\t")
  screen_has(pty, "Prompting")
  pty:write("j\r")
  logged(f, "move --display R")
  quit(pty)
  logged(f, "stop")
  H.eq(H.json_decode(H.read(f.state)).displays,
    { panel = "L", showcase = "R", prompting = "C" })
end)

T("a design that does not start says why", function()
  local f = setup("L\\nC\\nR\\n")
  local pty = panel(f)
  logged(f, "show --display C " .. f.dock .. "/today")
  pty:write("p")
  screen_has(pty, "start")
  quit(pty)
  logged(f, "stop")
end)

T("a new design appears and a changed one is shown again", function()
  local f = setup("L\\nC\\nR\\n")
  local pty = panel(f)
  logged(f, "show --display C " .. f.dock .. "/today")
  design(f.dock .. "/bold", "Boldly")
  screen_has(pty, "Boldly")
  H.write(f.log, "")
  H.write(f.dock .. "/today/layout.json", "{}")
  logged(f, "show --display C " .. f.dock .. "/today")
  quit(pty)
  logged(f, "stop")
end)

T("a damaged state file is left alone", function()
  local f = setup("L\\nC\\nR\\n")
  H.mkdirp(f.home .. "/.local/state/tamlinux/workshop")
  H.write(f.state, "not json")
  local pty = panel(f)
  screen_has(pty, "damaged")
  pty:write("c")
  quit(pty)
  H.eq(H.read(f.state), "not json")
end)

T("without tam-twig a graphical workshop is not offered", function()
  local f = setup("L\\n")
  f.env.TAM_WORKSHOP_SHOWCASE = f.home .. "/absent"
  local r = run(f)
  H.eq(r.code, 1)
  H.contains(r.err, "no workshop")
end)

T("ending the panel closes the showcase", function()
  local f = setup("L\\nC\\nR\\n")
  local pty = panel(f)
  logged(f, "show --display C " .. f.dock .. "/today")
  pty:close(0) -- sends SIGTERM; closing its window sends SIGHUP
  logged(f, "stop")
end)
