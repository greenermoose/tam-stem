-- CLI tests for tam-open.
package.path = "../../../tests/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local suite = T.suite("tam-open CLI")

local BIN = "./build/tam-open"
local PNG_1X1 = H.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABAQMAAAAl21bKAAAAIGNIUk0AAHomAACAhAAA+gAAAIDoAAB1MAAA6mAAADqYAAAXcJy6UTwAAAADUExURf8AABniCTcAAAAHdElNRQfqCwYNCDDPaNV+AAAAJXRFWHRkYXRlOmNyZWF0ZQAyMDI2LTExLTA2VDEzOjA4OjQ4KzAwOjAwG85jWQAAACV0RVh0ZGF0ZTptb2RpZnkAMjAyNi0xMS0wNlQxMzowODo0OCswMDowMGqT2+UAAAAodEVYdGRhdGU6dGltZXN0YW1wADIwMjYtMTEtMDZUMTM6MDg6NDgrMDA6MDA9hvo6AAAACklEQVQI12NgAAAAAgAB4iG8MwAAAABJRU5ErkJggg==")

local function random_bytes(n)
  local f = assert(io.open("/dev/urandom", "rb"))
  local data = assert(f:read(n))
  f:close()
  return data
end

local function make_tool(dir, name, body)
  local path = dir .. "/" .. name
  H.write(path, "#!/bin/sh\n" .. body .. "\n")
  H.chmod("755", path)
  return path
end

local function wait_for_file(path, timeout)
  local deadline = P.now() + (timeout or 2.0)
  while P.now() < deadline do
    if H.isfile(path) then return true end
    P.sleep(0.05)
  end
  return H.isfile(path)
end

local function with_fixture(fn)
  T.with_tempdir(function(tmp)
    local bindir = tmp .. "/bin"
    H.mkdirp(bindir)
    local marker = tmp .. "/marker"
    local base_env = H.ambient_env()
    -- Keep installed Tamlinux programs out: each test offers its own, and
    -- without them tam-open must fall back to other tools.
    local path = { bindir }
    for dir in (base_env.PATH or ""):gmatch("[^:]+") do
      local ours = io.open(dir .. "/tam-view") or io.open(dir .. "/tam-taos")
        or io.open(dir .. "/tam-dump") or io.open(dir .. "/tam-file")
      if ours then ours:close() else path[#path + 1] = dir end
    end
    base_env.PATH = table.concat(path, ":")
    base_env.WAYLAND_DISPLAY = nil
    base_env.DISPLAY = nil
    base_env.EDITOR = nil
    local function run_cmd(args, env_override)
      local env = {}
      for k, v in pairs(env_override or base_env) do env[k] = v end
      local argv = { BIN }
      for _, a in ipairs(args or {}) do argv[#argv + 1] = a end
      return P.run(argv, { env = env, clear_env = true, timeout = 10 })
    end
    local function copy_env(extra)
      local env = {}
      for k, v in pairs(base_env) do env[k] = v end
      for k, v in pairs(extra or {}) do env[k] = v end
      return env
    end
    fn({ tmp = tmp, bindir = bindir, marker = marker, env = base_env, run = run_cmd, copy_env = copy_env })
  end)
end

suite.test("help", function()
  with_fixture(function(f)
    local p = f.run({ "--help" })
    T.eq(p.code, 0)
    T.contains(p.stdout, "tam-open")
  end)
end)

suite.test("version", function()
  with_fixture(function(f)
    local p = f.run({ "--version" })
    T.eq(p.code, 0)
    T.eq(p.stdout:match("^%s*(.-)%s*$"), "0.3.5")
  end)
end)

suite.test("unknown option", function()
  with_fixture(function(f)
    local p = f.run({ "--bogus" })
    T.eq(p.code, 1)
    T.contains(p.stderr, "unknown option")
  end)
end)

suite.test("no target", function()
  with_fixture(function(f)
    local p = f.run({})
    T.eq(p.code, 1)
    T.contains(p.stderr, "Usage")
  end)
end)

suite.test("multiple targets", function()
  with_fixture(function(f)
    local a, b = f.tmp .. "/a.txt", f.tmp .. "/b.txt"
    H.write(a, "a")
    H.write(b, "b")
    local p = f.run({ a, b })
    T.eq(p.code, 1)
    T.contains(p.stderr, "only one target")
  end)
end)

suite.test("url graphical", function()
  with_fixture(function(f)
    make_tool(f.bindir, "tam-launch-browser", 'printf "%s\\n" "$@" > "' .. f.marker .. '"')
    local p = f.run({ "https://example.com" }, f.copy_env({ WAYLAND_DISPLAY = "wayland-1" }))
    T.eq(p.code, 0)
    T.ok(wait_for_file(f.marker))
    T.contains(H.read(f.marker), "https://example.com")
  end)
end)

suite.test("url tty", function()
  with_fixture(function(f)
    make_tool(f.bindir, "lynx", 'printf "%s\\n" "$@" > "' .. f.marker .. '"')
    local p = f.run({ "https://example.com" })
    T.eq(p.code, 0)
    T.ok(H.isfile(f.marker))
    T.contains(H.read(f.marker), "https://example.com")
  end)
end)

suite.test("directory tty", function()
  with_fixture(function(f)
    local d = f.tmp .. "/dir"
    H.mkdirp(d)
    H.write(d .. "/file.txt", "x")
    local p = f.run({ d })
    T.eq(p.code, 0)
    T.contains(p.stdout, "file.txt")
  end)
end)

suite.test("directory graphical", function()
  with_fixture(function(f)
    make_tool(f.bindir, "tam-launch-nautilus", 'printf "%s\\n" "$@" > "' .. f.marker .. '"')
    local d = f.tmp .. "/dir2"
    H.mkdirp(d)
    local p = f.run({ d }, f.copy_env({ DISPLAY = ":0" }))
    T.eq(p.code, 0)
    T.ok(wait_for_file(f.marker))
    T.contains(H.read(f.marker), d)
  end)
end)

suite.test("pdf graphical", function()
  with_fixture(function(f)
    make_tool(f.bindir, "zathura", 'printf "%s\\n" "$@" > "' .. f.marker .. '"')
    local doc = f.tmp .. "/doc.pdf"
    H.write(doc, "%PDF-1.4\n")
    local p = f.run({ doc }, f.copy_env({ WAYLAND_DISPLAY = "wayland-1" }))
    T.eq(p.code, 0)
    T.ok(wait_for_file(f.marker))
    T.contains(H.read(f.marker), doc)
  end)
end)

suite.test("pdf tty", function()
  with_fixture(function(f)
    make_tool(f.bindir, "pdftotext", 'printf "PDF TEXT\\n"')
    make_tool(f.bindir, "less", "cat")
    local doc = f.tmp .. "/doc.pdf"
    H.write(doc, "%PDF-1.4\n")
    local p = f.run({ doc })
    T.eq(p.code, 0)
    T.contains(p.stdout, "PDF TEXT")
  end)
end)

suite.test("image tty fails", function()
  with_fixture(function(f)
    local img = f.tmp .. "/image.png"
    H.write(img, PNG_1X1)
    local env = f.copy_env({ PATH = f.bindir })
    local p = f.run({ img }, env)
    T.ok(p.code ~= 0)
    T.contains(p.stderr, "text console")
    make_tool(f.bindir, "chafa", 'printf "%s\\n" "$@" > "' .. f.marker .. '"')
    p = f.run({ img }, env)
    T.eq(p.code, 0, p.stderr)
    T.contains(H.read(f.marker), img)
  end)
end)

suite.test("text file", function()
  with_fixture(function(f)
    make_tool(f.bindir, "tam-edit", 'printf "%s\\n" "$@" > "' .. f.marker .. '"')
    local txt = f.tmp .. "/notes.txt"
    H.write(txt, "hello\n")
    local p = f.run({ txt })
    T.eq(p.code, 0)
    T.ok(H.isfile(f.marker))
    T.contains(H.read(f.marker), txt)
  end)
end)

suite.test("micro fallback when tam-edit is unavailable", function()
  with_fixture(function(f)
    make_tool(f.bindir, "micro", 'printf "%s\\n" "$@" > "' .. f.marker .. '"')
    local txt = f.tmp .. "/fallback.txt"
    H.write(txt, "hello\n")
    local p = f.run({ txt }, f.copy_env({ PATH = f.bindir }))
    T.eq(p.code, 0, p.stderr)
    T.contains(H.read(f.marker), txt)
  end)
end)

suite.test("seven editor words leave room for path and terminator", function()
  with_fixture(function(f)
    make_tool(f.bindir, "edit", 'printf "%s" "$7" > "' .. f.marker .. '"')
    local txt = f.tmp .. "/file name.txt"
    H.write(txt, "hello")
    local p = f.run({ "--edit", txt }, f.copy_env({ EDITOR = "edit a b c d e f" }))
    T.eq(p.code, 0, p.stderr)
    T.eq(H.read(f.marker), txt)
  end)
end)

suite.test("tam-edit preferred when both editors are available", function()
  with_fixture(function(f)
    make_tool(f.bindir, "tam-edit", 'printf "%s\\n" "$@" > "' .. f.marker .. '"')
    make_tool(f.bindir, "micro", "exit 99")
    local txt = f.tmp .. "/preferred.txt"
    H.write(txt, "hello\n")
    local p = f.run({ txt }, f.copy_env({ PATH = f.bindir }))
    T.eq(p.code, 0, p.stderr)
    T.contains(H.read(f.marker), txt)
  end)
end)

suite.test("binary fallback", function()
  with_fixture(function(f)
    make_tool(f.bindir, "hexyl", 'printf "%s\\n" "$@" > "' .. f.marker .. '"')
    local blob = f.tmp .. "/blob.bin"
    H.write(blob, random_bytes(256))
    local p = f.run({ blob })
    T.eq(p.code, 0)
    T.ok(H.isfile(f.marker))
    T.contains(H.read(f.marker), blob)
  end)
end)

suite.test("edit flag", function()
  with_fixture(function(f)
    make_tool(f.bindir, "hexedit", 'printf "%s\\n" "$@" > "' .. f.marker .. '"')
    local blob = f.tmp .. "/blob.bin"
    H.write(blob, random_bytes(256))
    local p = f.run({ "--edit", blob })
    T.eq(p.code, 0)
    T.ok(H.isfile(f.marker))
  end)
end)

suite.test("unknown fails without xdg", function()
  with_fixture(function(f)
    local blob = f.tmp .. "/mystery"
    H.write(blob, random_bytes(64))
    local p = f.run({ blob }, f.copy_env({ PATH = f.bindir }))
    T.ok(p.code ~= 0)
    T.ok(p.stderr:find("no hex viewer", 1, true) or p.stderr:find("detected type", 1, true), p.stderr)
  end)
end)

suite.test("leading dash path", function()
  with_fixture(function(f)
    make_tool(f.bindir, "tam-edit", 'printf "%s\\n" "$@" > "' .. f.marker .. '"')
    local txt = f.tmp .. "/-weird.txt"
    H.write(txt, "hi")
    local p = f.run({ "--", txt })
    T.eq(p.code, 0)
    T.ok(H.isfile(f.marker))
  end)
end)

suite.test("file url", function()
  with_fixture(function(f)
    make_tool(f.bindir, "tam-edit", 'printf "%s\\n" "$@" > "' .. f.marker .. '"')
    local txt = f.tmp .. "/notes.txt"
    H.write(txt, "hello")
    local p = f.run({ "file://" .. txt })
    T.eq(p.code, 0)
    T.ok(H.isfile(f.marker))
  end)
end)

suite.test("file url is percent decoded", function()
  with_fixture(function(f)
    make_tool(f.bindir, "tam-edit", 'printf "%s\\n" "$@" > "' .. f.marker .. '"')
    local txt = f.tmp .. "/my notes+1.txt"
    H.write(txt, "hello")
    local url = "file://localhost" .. txt:gsub(" ", "%%20")
    local p = f.run({ url })
    T.eq(p.code, 0, p.stderr)
    T.eq(H.read(f.marker):match("^%s*(.-)%s*$"), txt)
  end)
end)

suite.test("file url on another host is refused", function()
  with_fixture(function(f)
    local p = f.run({ "file://elsewhere/etc/hostname" })
    T.eq(p.code, 1)
    T.contains(p.stderr, "not a local file URL")
  end)
end)

suite.test("graphical tool that cannot start is reported", function()
  with_fixture(function(f)
    local tool = f.bindir .. "/zathura"
    H.write(tool, "#!/nonexistent/interpreter\n")
    H.chmod("755", tool)
    local doc = f.tmp .. "/doc.pdf"
    H.write(doc, "%PDF-1.4\n")
    local p = f.run({ doc }, f.copy_env({ WAYLAND_DISPLAY = "wayland-1" }))
    T.eq(p.code, 127)
    T.contains(p.stderr, "could not start zathura")
  end)
end)

suite.test("character cut by the sample is still text", function()
  with_fixture(function(f)
    make_tool(f.bindir, "tam-edit", 'printf "%s\\n" "$@" > "' .. f.marker .. '"')
    make_tool(f.bindir, "hexyl", "exit 99")
    local txt = f.tmp .. "/long.txt"
    H.write(txt, string.rep("a", 65535) .. "\195\169 tail\n")
    local p = f.run({ txt }, f.copy_env({ MAGIC = f.tmp .. "/no-such-magic" }))
    T.eq(p.code, 0, p.stderr)
    T.contains(H.read(f.marker), txt)
  end)
end)

-- Stand-ins for the Tamlinux viewers, each recording what it was given.
local function viewers(f, names)
  for _, name in ipairs(names) do
    make_tool(f.bindir, name, 'printf "%s\\n" "' .. name .. '" "$@" > "' .. f.marker .. '"')
  end
end

local function samples(f)
  local dir = f.tmp .. "/folder"
  H.mkdirp(dir)
  local files = {
    text = { "notes.txt", "hello\n" },
    markdown = { "notes.md", "# Title\n" },
    empty = { "empty", "" },
    binary = { "program", "\127ELF\2\1\1" .. string.rep("\0", 57) },
    pdf = { "doc.pdf", "%PDF-1.4\n" },
  }
  local paths = { folder = dir }
  for kind, file in pairs(files) do
    paths[kind] = f.tmp .. "/" .. file[1]
    H.write(paths[kind], file[2])
  end
  return paths
end

local WANT = {
  text = "tam-view", markdown = "tam-view", empty = "tam-view",
  binary = "tam-dump", folder = "tam-file",
}

-- With no terminal on our side (the test runner's pipes), tam-view and
-- tam-file open a window on the desktop, and tam-dump goes through
-- tam-launch-tui.
for _, desktop in ipairs({ false, true }) do
  suite.test(desktop and "our programs on the desktop" or "our programs on a console", function()
    with_fixture(function(f)
      viewers(f, { "tam-view", "tam-dump", "tam-file", "tam-taos" })
      make_tool(f.bindir, "tam-launch-tui",
        'printf "%s\\n" tam-launch-tui "$@" > "' .. f.marker .. '"')
      local env = f.copy_env(desktop and { WAYLAND_DISPLAY = "wayland-1" } or {})
      for kind, path in pairs(samples(f)) do
        local want = WANT[kind]
        if kind == "pdf" then want = desktop and "tam-taos" or nil end
        if want then
          os.remove(f.marker)
          local p = f.run({ path }, env)
          T.eq(p.code, 0, kind .. ": " .. p.stderr)
          T.ok(wait_for_file(f.marker), kind)
          P.sleep(0.05)
          local expect = want .. "\n" .. path .. "\n"
          if desktop and (want == "tam-view" or want == "tam-file") then
            expect = want .. "\n--gui\n--\n" .. path .. "\n"
          elseif desktop and want ~= "tam-taos" then expect = "tam-launch-tui\n" .. expect end
          T.eq(H.read(f.marker), expect, kind)
        end
      end
    end)
  end)
end

suite.test("--edit edits text instead of viewing it", function()
  with_fixture(function(f)
    viewers(f, { "tam-view", "tam-edit" })
    local path = samples(f).text
    local p = f.run({ "--edit", path })
    T.eq(p.code, 0, p.stderr)
    T.eq(H.read(f.marker), "tam-edit\n" .. path .. "\n")
  end)
end)

suite.test("--edit on the desktop opens tam-edit in a window", function()
  for editor, expect in pairs({
    [""] = "tam-edit\n--gui\n--\n", ["tam-edit"] = "tam-edit\n--gui\n--\n",
    ["tam-edit --tui"] = "tam-launch-tui\ntam-edit\n--tui\n",
  }) do
    with_fixture(function(f)
      viewers(f, { "tam-view", "tam-edit" })
      make_tool(f.bindir, "tam-launch-tui",
        'printf "%s\\n" tam-launch-tui "$@" > "' .. f.marker .. '"')
      local path = samples(f).text
      local p = f.run({ "--edit", path }, f.copy_env({ WAYLAND_DISPLAY = "wayland-1", EDITOR = editor }))
      T.eq(p.code, 0, p.stderr)
      T.ok(wait_for_file(f.marker), editor)
      P.sleep(0.05)
      T.eq(H.read(f.marker), expect .. path .. "\n", editor)
    end)
  end
end)

suite.test("relative names are handed on in full", function()
  with_fixture(function(f)
    viewers(f, { "tam-view" })
    local p = f.run({ "--", "Makefile" })
    T.eq(p.code, 0, p.stderr)
    T.contains(H.read(f.marker), "/tam-open/Makefile\n")
  end)
end)

suite.test("documents keep their desktop application", function()
  with_fixture(function(f)
    viewers(f, { "tam-dump", "xdg-open" })
    local doc = f.tmp .. "/letter.doc"
    H.write(doc, "\208\207\17\224\161\177\26\225" .. string.rep("\0", 504))
    local p = f.run({ doc }, f.copy_env({ WAYLAND_DISPLAY = "wayland-1" }))
    T.eq(p.code, 0, p.stderr)
    T.ok(wait_for_file(f.marker))
    P.sleep(0.05)
    T.eq(H.read(f.marker), "xdg-open\n" .. doc .. "\n")
  end)
end)

suite.test("no terminal on the desktop is reported", function()
  with_fixture(function(f)
    viewers(f, { "tam-dump" })
    local path = samples(f).binary
    local p = f.run({ path }, f.copy_env({ WAYLAND_DISPLAY = "wayland-1", PATH = f.bindir }))
    T.eq(p.code, 127)
    T.contains(p.stderr, "tam-launch-tui is missing")
  end)
end)

suite.test("refusals say why", function()
  with_fixture(function(f)
    local p = f.run({ f.tmp .. "/absent" })
    T.eq(p.code, 1)
    T.contains(p.stderr, "No such file")

    local locked = f.tmp .. "/locked"
    H.write(locked, "x")
    H.chmod("000", locked)
    p = f.run({ locked })
    T.eq(p.code, 1)
    T.contains(p.stderr, "Permission denied")

    local pipe = f.tmp .. "/pipe"
    T.eq(P.run({ "mkfifo", pipe }, { timeout = 5 }).code, 0)
    p = f.run({ pipe })
    T.eq(p.code, 1)
    T.contains(p.stderr, "named pipe")

    p = f.run({ "/dev/null" })
    T.eq(p.code, 1)
    T.contains(p.stderr, "character device")
  end)
end)

local ffi = require("ffi")
require("tam_test.pty") -- declares openpty, read and fcntl
ffi.cdef[[ long tam_open_write(int fd, const void *data, unsigned long n) __asm__("write"); ]]

-- Run tam-open on a terminal as tam-file does, press Enter when it asks, and
-- return its exit status, what it showed, and whether it asked. The limit
-- only ends a failed run.
local function on_terminal(f, target, extra)
  local env = f.copy_env({ PATH = f.bindir })
  for k, v in pairs(extra) do env[k] = v end
  local master, slave = ffi.new("int[1]"), ffi.new("int[1]")
  local size = ffi.new("struct tam_test_winsize", { 24, 80 })
  assert(ffi.C.tam_test_openpty(master, slave, nil, nil, size) == 0)
  local fd = master[0]
  assert(ffi.C.tam_test_pty_fcntl(fd, 4, ffi.cast("int", 2048)) == 0)
  local child = P.spawn({ BIN, target },
    { terminal = { master = fd, slave = slave[0] }, env = env, clear_env = true })
  ffi.C.close(slave[0])
  local text, asked, buffer = "", false, ffi.new("char[4096]")
  local deadline = P.now() + 10
  while P.now() < deadline do
    local n = tonumber(ffi.C.tam_test_pty_read(fd, buffer, 4096))
    if n > 0 then
      text = text .. ffi.string(buffer, n)
      if not asked and text:find("Press Enter to return", 1, true) then
        asked = true
        assert(child:poll() == nil, "it did not wait")
        ffi.C.tam_open_write(fd, "\r", 1)
      end
    elseif child:poll() ~= nil then
      break
    else
      P.sleep(0.005)
    end
  end
  T.ok(P.now() < deadline, "tam-open did not end: " .. text)
  ffi.C.close(fd)
  return child:finish().code, text, asked
end

suite.test("text stays until Enter when the caller asks", function()
  with_fixture(function(f)
    local hold = { TAM_OPEN_HOLD = "1" }
    make_tool(f.bindir, "chafa", 'printf "A PICTURE\\n"')
    make_tool(f.bindir, "tam-view", 'printf "HOLD=%s.\\n" "$TAM_OPEN_HOLD"')
    local img, txt = f.tmp .. "/image.png", f.tmp .. "/notes.txt"
    H.write(img, PNG_1X1)
    H.write(txt, "hello\n")

    -- A tool that prints and ends.
    local code, text, asked = on_terminal(f, img, hold)
    T.eq(code, 0)
    T.contains(text, "A PICTURE")
    T.ok(asked)
    -- A refusal.
    code, text, asked = on_terminal(f, f.tmp .. "/absent", hold)
    T.eq(code, 1)
    T.contains(text, "No such file")
    T.ok(asked)
    -- A viewer has its own way out, and is not told to wait itself.
    code, text, asked = on_terminal(f, txt, hold)
    T.eq(code, 0)
    T.contains(text, "HOLD=.")
    T.ok(not asked)
    -- Nobody asked.
    code, text, asked = on_terminal(f, img, {})
    T.eq(code, 0)
    T.contains(text, "A PICTURE")
    T.ok(not asked)
  end)
end)

suite.test("without a terminal nothing waits", function()
  with_fixture(function(f)
    local p = f.run({ f.tmp .. "/absent" }, f.copy_env({ TAM_OPEN_HOLD = "1" }))
    T.eq(p.code, 1)
    T.ok(not p.stderr:find("Press Enter", 1, true))
  end)
end)

suite.test("leaving the pager early is not a failure", function()
  with_fixture(function(f)
    make_tool(f.bindir, "pdftotext", "exec yes text")
    make_tool(f.bindir, "less", "exec head -c 10")
    local doc = f.tmp .. "/doc.pdf"
    H.write(doc, "%PDF-1.4\n")
    local p = f.run({ doc })
    T.eq(p.code, 0, p.stderr)
    T.eq(p.stderr, "")
    make_tool(f.bindir, "pdftotext", "echo partial; exit 3")
    T.eq(f.run({ doc }).code, 3)
  end)
end)

return suite
