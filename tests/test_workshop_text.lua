--- tam-workshop: text designs, shown in this terminal with real programs in
--- them. There is no tam-workshop-showcase here at all.
local H = require("harness")
local proc = require("tam.proc")

local ROOT = H.ROOT
local BIN = os.getenv("TAM_WORKSHOP_TEST_BIN")
  or (ROOT .. "/src/commands/tam-workshop/build/tam-workshop")

local T = H.suite("test_workshop_text")

if os.getenv("TAM_WORKSHOP_TEST_BIN") == nil and not H.isfile(BIN) then
  local args = { "make", "-C", ROOT .. "/src/commands/tam-workshop", "all" }
  local prefix = os.getenv("LIBTAM_PREFIX")
  if prefix then args[#args + 1] = "LIBTAM_PREFIX=" .. prefix end
  local r = H.run(args, { timeout = 60 })
  if r.code ~= 0 then error("Cannot build tam-workshop:\n" .. r.out .. r.err) end
end

-- A workspace with nothing in it but the person's shell.
local SHELL = { panes = {} }

local function design(dir, name)
  H.mkdirp(dir)
  H.write(dir .. "/design.json",
    H.json_encode({ name = name, about = "About " .. name, try = { "Look at it" } }))
end

local function run(f, ...)
  return H.run({ BIN, ... }, { env = f.env, timeout = 10 })
end

local function panel(f, rows, cols)
  return proc.pty_spawn({ BIN, "panel" },
    { env = f.env, rows = rows or 24, cols = cols or 90 })
end

local function quit(pty)
  pty:write("q")
  H.eq(pty:close(5), 0)
end

-- Only changed cells are written, so look for one new word.
local function screen_has(pty, text)
  local seen = ""
  H.wait_for(function()
    seen = seen .. (pty:read_available(0.2, 0.01) or "")
    return seen:find(text, 1, true) ~= nil
  end, H.now() + 5, "not on the screen: " .. text)
end

local F12 = "\27[24~"
local SHIPPED = ROOT .. "/src/share/workshops"

-- One text design, "one", with a shell in its first workspace.
local function text_setup(screen)
  local home = H.tmpdir("workshop-text-")
  local f = { home = home, path = home .. "/ws/lab" }
  design(f.path .. "/one", "One")
  f.screen = f.path .. "/one/screen.json"
  H.write(f.screen, H.json_encode(screen or { workspaces = { SHELL } }))
  H.write(f.path .. "/workshop.json",
    H.json_encode({ title = "Lab", kind = "text", about = "" }))
  H.mkdirp(home .. "/run")
  f.env = { HOME = home, PATH = "/usr/bin:/bin", TERM = "xterm-256color",
    LANG = "C.UTF-8", SHELL = "/bin/sh", XDG_RUNTIME_DIR = home .. "/run",
    TAM_WORKSHOP_PATH = home .. "/ws", TAM_BALM_SOCKET = "outside",
    TAM_WORKSHOP_SHOWCASE = home .. "/absent" }
  return f
end

local function show(f, rows, cols)
  return proc.pty_spawn({ BIN, "show", f.path .. "/one" },
    { env = f.env, rows = rows or 25, cols = cols or 80 })
end

-- Show the design that the panel is at, and wait until it takes keys.
local function open(pty)
  pty:write("\r")
  screen_has(pty, "Back to the workshop")
end

local function type_line(pty, line, answer)
  pty:write(line .. "\r")
  screen_has(pty, answer)
end

local function nothing_left(f)
  local names = H.run({ "ls", f.home .. "/run" }).out
  H.eq(names:find("tam-workshop-text", 1, true), nil, names)
end

local function ends(f, pty)
  pty:write(F12)
  H.eq(pty:close(5), 0)
  nothing_left(f)
end

for _, size in ipairs{ { 25, 80 }, { 43, 132 } } do
  T(("both sample designs can be used and chosen at %dx%d"):format(size[2], size[1]), function()
    local f = text_setup()
    f.env.TAM_WORKSHOP_PATH = SHIPPED
    local r = run(f, "check", SHIPPED .. "/status-line")
    H.eq(r.code, 0, r.err)
    local pty = panel(f, size[1], size[2])
    screen_has(pty, "Note ]")
    open(pty)
    -- One row for the status line and one for the way back.
    type_line(pty, "stty size", ("%d %d"):format(size[1] - 2, size[2]))
    pty:write(F12)
    screen_has(pty, "Back from Today")
    pty:write("n")
    screen_has(pty, "Back to the workshop")
    type_line(pty, "cat Documents/notes.md -", "drawings")
    pty:write("\0272")
    screen_has(pty, "1 cat")
    pty:write(F12)
    screen_has(pty, "Back from Names")
    pty:write("c")
    screen_has(pty, "chose")
    quit(pty)
    nothing_left(f)
    H.eq(run(f, "picks").out, "status-line/names\tchosen\n")
  end)
end

T("programs get the new size when the terminal changes", function()
  local f = text_setup()
  local pty = show(f)
  type_line(pty, "stty size", "24 80")
  pty:resize(43, 132)
  screen_has(pty, "Back to the workshop")
  type_line(pty, "stty size", "42 132")
  ends(f, pty)
end)

T("programs have a private home and cannot reach tam-balm", function()
  local f = text_setup()
  local pty = show(f)
  type_line(pty, "echo ${HOME#$OLD}", "/run/tam-workshop-text.")
  type_line(pty, "echo [$TAM_BALM_SOCKET$TAM_LAST_FOOTER]", "[]")
  type_line(pty, "sudo rm x", "Not run in a workshop: sudo rm x")
  type_line(pty, "cat Documents/budget.csv", "Brushes")
  ends(f, pty)
end)

T("files last until Reset", function()
  local f = text_setup()
  local pty = panel(f)
  screen_has(pty, "F12 comes back")
  open(pty)
  type_line(pty, "echo kept > new; echo o''k", "ok")
  pty:write(F12)
  screen_has(pty, "Back from One")
  open(pty)
  type_line(pty, "cat new", "kept")
  pty:write(F12)
  screen_has(pty, "Back")
  pty:write("r")
  screen_has(pty, "Back to the workshop")
  type_line(pty, "cat new || echo go''ne", "gone")
  pty:write(F12)
  screen_has(pty, "Back")
  quit(pty)
  nothing_left(f)
end)

T("a program that ended starts again with Enter", function()
  local f = text_setup({ workspaces = {
    { panes = { { run = { "sh", "-c", "echo st''arted; read x" } } } } } })
  local pty = show(f)
  screen_has(pty, "started")
  pty:write("\r")
  screen_has(pty, "has ended")
  pty:write("\r")
  screen_has(pty, "started")
  ends(f, pty)
end)

T("Alt goes to workspaces and panes, and a click does too", function()
  local f = text_setup({
    lines = { { at = "top", left = { "workspaces" } } },
    workspaces = { { panes = {
      { run = { "sh", "-c", "read x; echo left$x; read x" } },
      { run = { "sh", "-c", "read x; echo right$x; read x" } } } }, SHELL } })
  local pty = show(f)
  screen_has(pty, "Next pane")
  pty:write("1\r")
  screen_has(pty, "left1")
  pty:write("\27\t2\r")
  screen_has(pty, "right2")
  pty:write("\0272")
  type_line(pty, "echo se''cond", "second")
  pty:write("\27[<0;2;1M\27[<0;2;1m")
  screen_has(pty, "right2")
  -- The bottom row goes back, as F12 does.
  pty:write("\27[<0;3;25M")
  H.eq(pty:close(5), 0)
  nothing_left(f)
end)

T("a menu runs a program or says what it would do", function()
  local f = text_setup({
    lines = { { at = "bottom", right = { { item = "menu", label = "Go",
      key = "Alt+g", entries = {
        { label = "Turn off", say = "Would turn off" },
        { label = "Greet", run = { "sh", "-c", "echo gree''ted; read x" } } } } } } },
    workspaces = { SHELL, SHELL } })
  local pty = show(f)
  screen_has(pty, "Workspace")
  pty:write("\27g")
  screen_has(pty, "Turn off")
  pty:write("\r")
  screen_has(pty, "Would turn off")
  pty:write("\27ggreet\r")
  screen_has(pty, "greeted")
  -- F12 works over an open menu.
  pty:write("\27g")
  screen_has(pty, "Turn off")
  ends(f, pty)
end)

T("a mistake in a design is told, and a change is shown at once", function()
  local f = text_setup()
  local pty = show(f)
  screen_has(pty, "Back to the workshop")
  H.write(f.screen, H.json_encode({ workspace = { SHELL } }))
  screen_has(pty, 'does not take "workspace"')
  local r = run(f, "check", f.path)
  H.eq(r.code, 1)
  H.contains(r.err, 'does not take "workspace"')
  H.write(f.screen, H.json_encode({ workspaces = { SHELL },
    lines = { { left = { { item = "text", text = "New line" } } } } }))
  screen_has(pty, "New line")
  ends(f, pty)
  H.write(f.screen, H.json_encode({ workspaces = { SHELL },
    lines = { { left = { "weather" } } } }))
  H.contains(run(f, "check", f.path).err, 'no item "weather"')
  pty = panel(f, 25, 130)
  screen_has(pty, "F12 comes back")
  pty:write("\r")
  screen_has(pty, 'no item "weather"')
  quit(pty)
  nothing_left(f)
end)

T("closing leaves no program behind", function()
  local f = text_setup()
  local pids = f.home .. "/pids"
  for _, close in ipairs{ "key", "signal" } do
    local pty = panel(f)
    screen_has(pty, "F12 comes back")
    open(pty)
    type_line(pty, "(trap '' HUP TERM; exec sleep 300) & echo $! $$ > " .. pids
      .. "; echo o''k", "ok")
    if close == "key" then
      pty:write(F12)
      screen_has(pty, "Back from")
      quit(pty)
    else
      -- As when the window closes: the panel ends while a design is shown.
      H.run({ "kill", tostring(pty.pid) })
      pty:close(5)
    end
    for pid in H.read(pids):gmatch("%d+") do
      H.eq(H.isfile("/proc/" .. pid .. "/stat"), false, "still running: " .. pid)
    end
    nothing_left(f)
  end
end)
