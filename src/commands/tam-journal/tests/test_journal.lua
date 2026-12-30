-- Exercise the real journal binary with isolated homes and deterministic editors.
package.path = "../../../tests/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local suite = T.suite("tam-journal")

local BIN = os.getenv("TAM_JOURNAL_TEST_BIN") or "./build/tam-journal"

local FAKE_EDITOR = [=[#!/usr/bin/env lua5.5
local ffi = require("ffi")
ffi.cdef[[
struct ts { long sec, nsec; };
int nanosleep(const struct ts *req, struct ts *rem);
int mkdir(const char *path, unsigned int mode);
]]
local p = arg[1]
local function write_file(path, text)
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
end
local function exists(path)
  local f = io.open(path, "rb")
  if f then f:close(); return true end
  return false
end
local ready = os.getenv("READY")
if ready then
  write_file(ready, "")
  local go = os.getenv("GO")
  local req = ffi.new("struct ts", { 0, 10000000 })
  while not exists(go) do ffi.C.nanosleep(req, nil) end
end
local text = os.getenv("TEXT")
if text then write_file(p, text) end
local outside = os.getenv("OUTSIDE")
if outside then write_file(outside, "outside edit") end
local block = os.getenv("BLOCK_SAVE")
if block then ffi.C.mkdir(block, tonumber("755", 8)) end
os.exit(tonumber(os.getenv("EDITOR_EXIT") or "0"))
]=]

local function with_fixture(fn)
  T.with_tempdir(function(root)
    local home = root .. "/home"
    H.mkdirp(home)
    local journal = home .. "/Journal"
    local editor = root .. "/micro"
    H.write(editor, FAKE_EDITOR)
    H.chmod("755", editor)
    local base_env = {
      HOME = home,
      PATH = root .. ":/usr/bin",
      LUA_CPATH_5_5 = os.getenv("LUA_CPATH_5_5"),
      TZ = "UTC",
      LANG = "C.UTF-8",
    }
    local function run_journal(args, extra_env)
      local env = {}
      for k, v in pairs(base_env) do env[k] = v end
      for k, v in pairs(extra_env or {}) do env[k] = v end
      local argv = { BIN }
      for _, a in ipairs(args) do argv[#argv + 1] = a end
      return P.run(argv, { env = env, clear_env = true, timeout = 10 })
    end
    local function drafts()
      local dir = journal .. "/.drafts"
      if not H.isdir(dir) then return {} end
      local out = {}
      for _, name in ipairs(H.listdir(dir)) do
        out[#out + 1] = dir .. "/" .. name
      end
      return out
    end
    fn({
      root = root,
      home = home,
      journal = journal,
      editor = editor,
      day = journal .. "/2026-11-11.txt",
      env = base_env,
      run = run_journal,
      drafts = drafts,
    })
  end)
end

suite.test("invalid dates and options have no side effect", function()
  with_fixture(function(f)
    for _, args in ipairs({
      { "--date", "2026-02-29" }, { "--date", "2026-13-01" },
      { "--date", "../escape" }, { "--date", "0000-01-01" },
      { "--date", "2026-1-1" }, { "--date" }, { "other" }, { "add", "add" },
    }) do
      T.eq(f.run(args).code, 2, table.concat(args, " "))
      T.ok(not H.exists(f.journal))
    end
  end)
end)

suite.test("leap day and unicode are saved as plain text", function()
  with_fixture(function(f)
    local r = f.run({ "add", "--date", "2024-02-29" }, { TEXT = "Café — 日本語\nsecond line" })
    T.eq(r.code, 0, r.stderr)
    local text = H.read(f.journal .. "/2024-02-29.txt")
    T.contains(text, "Café — 日本語\nsecond line\n")
    H.match(text, "%[%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d%+0000%]")
  end)
end)

suite.test("blank capture and unchanged open cancel", function()
  with_fixture(function(f)
    for _, args in ipairs({ { "add", "--date", "2026-11-11" }, { "--date", "2026-11-11" } }) do
      local r = f.run(args)
      T.eq(r.code, 0, r.stderr)
      T.ok(not H.exists(f.day))
      T.eq(#f.drafts(), 0)
    end
  end)
end)

suite.test("append and full edit preserve exact text", function()
  with_fixture(function(f)
    for _, note in ipairs({ "first", "second" }) do
      local r = f.run({ "add", "--date", "2026-11-11" }, { TEXT = note })
      T.eq(r.code, 0, r.stderr)
    end
    T.contains(H.read(f.day), "first\n")
    T.contains(H.read(f.day), "second\n")
    T.eq(f.run({ "--date", "2026-11-11" }, { TEXT = "edited\n" }).code, 0)
    T.eq(H.read(f.day), "edited\n")
  end)
end)

suite.test("private modes and custom directory", function()
  with_fixture(function(f)
    local custom = f.root .. "/private/notes"
    local r = f.run({ "add", "--date", "2026-11-11" }, { TEXT = "private", TAM_JOURNAL_DIR = custom })
    T.eq(r.code, 0, r.stderr)
    T.eq(H.stat_mode(custom), "700")
    T.eq(H.stat_mode(custom .. "/2026-11-11.txt"), "600")
    T.ok(not H.exists(f.journal))
  end)
end)

suite.test("shared root and symlink root are refused", function()
  with_fixture(function(f)
    H.mkdirp(f.journal)
    H.chmod("755", f.journal)
    T.ok(f.run({ "add" }, { TEXT = "x" }).code ~= 0)
    H.rmtree(f.journal)
    H.symlink(f.root, f.journal)
    T.ok(f.run({ "add" }, { TEXT = "x" }).code ~= 0)
  end)
end)

suite.test("symlink day never changes target", function()
  with_fixture(function(f)
    H.mkdirp(f.journal)
    H.chmod("700", f.journal)
    local target = f.root .. "/precious"
    H.write(target, "keep")
    H.symlink(target, f.day)
    local r = f.run({ "add", "--date", "2026-11-11" }, { TEXT = "new" })
    T.ok(r.code ~= 0)
    T.eq(H.read(target), "keep")
    T.eq(H.read(f.drafts()[1]), "new")
  end)
end)

suite.test("failed editor preserves draft without touching day", function()
  with_fixture(function(f)
    local r = f.run({ "add", "--date", "2026-11-11" }, { TEXT = "saved draft", EDITOR_EXIT = "1" })
    T.eq(r.code, 1)
    T.contains(r.stderr, "Draft retained:")
    T.ok(not H.exists(f.day))
    T.eq(H.read(f.drafts()[1]), "saved draft")
  end)
end)

suite.test("external change is not overwritten", function()
  with_fixture(function(f)
    f.run({ "add", "--date", "2026-11-11" }, { TEXT = "before" })
    local r = f.run({ "--date", "2026-11-11" }, { TEXT = "my edit", OUTSIDE = f.day })
    T.eq(r.code, 1)
    T.eq(H.read(f.day), "outside edit")
    T.eq(H.read(f.drafts()[1]), "my edit")
  end)
end)

suite.test("save failure preserves saved draft", function()
  with_fixture(function(f)
    local r = f.run({ "add", "--date", "2026-11-11" }, { TEXT = "retained", BLOCK_SAVE = f.day })
    T.eq(r.code, 1)
    T.eq(H.read(f.drafts()[1]), "retained")
  end)
end)

suite.test("busy day retains quick note", function()
  with_fixture(function(f)
    local ready, go = f.root .. "/ready", f.root .. "/go"
    local env = {}
    for k, v in pairs(f.env) do env[k] = v end
    env.READY, env.GO, env.TEXT = ready, go, "long entry"
    local proc = P.spawn({ BIN, "--date", "2026-11-11" }, { env = env, clear_env = true })
    local ok, err = pcall(function()
      H.wait_for(function() return H.isfile(ready) end, H.now() + 5)
      T.ok(H.isfile(ready))
      local r = f.run({ "add", "--date", "2026-11-11" }, { TEXT = "quick note" })
      T.eq(r.code, 3, r.stderr)
      local found = false
      for _, p in ipairs(f.drafts()) do
        if H.read(p) == "quick note" then found = true; break end
      end
      T.ok(found, "quick note draft missing")
    end)
    H.write(go, "")
    local deadline = P.now() + 5
    while proc:poll() == nil and P.now() < deadline do P.sleep(0.01) end
    local finished = proc:finish()
    if not ok then error(err, 0) end
    T.eq(finished.code, 0, finished.stderr)
    T.eq(H.read(f.day), "long entry")
  end)
end)

suite.test("invalid utf8 in existing day is refused", function()
  with_fixture(function(f)
    H.mkdirp(f.journal)
    H.chmod("700", f.journal)
    H.write(f.day, "\255bad")
    local r = f.run({ "--date", "2026-11-11" }, { TEXT = "replacement" })
    T.eq(r.code, 1)
    T.eq(H.read(f.day), "\255bad")
  end)
end)

suite.test("daily default is fixed when capture starts", function()
  with_fixture(function(f)
    local expected = os.date("!%Y-%m-%d")
    local r = f.run({ "add" }, { TEXT = "today" })
    T.eq(r.code, 0, r.stderr)
    T.contains(H.read(f.journal .. "/" .. expected .. ".txt"), "today")
  end)
end)

suite.test("missing editor retains draft", function()
  with_fixture(function(f)
    H.unlink(f.editor)
    local r = f.run({ "add", "--date", "2026-11-11" }, { PATH = f.root })
    T.eq(r.code, 1)
    T.ok(#f.drafts() > 0)
  end)
end)

return suite
