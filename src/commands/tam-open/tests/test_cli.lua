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
    base_env.PATH = bindir .. ":" .. (base_env.PATH or "")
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
    T.eq(p.stdout:match("^%s*(.-)%s*$"), "0.2.1")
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

return suite
