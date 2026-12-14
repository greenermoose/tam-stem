-- Tests for default path resolution and CLI error reporting.
local HOME = os.getenv("HOME") or ""
package.path = "../../../tests/lua/?.lua;../../../../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local posix = require("tam.posix")
local tam_work = assert(loadfile("tam-work"))()
local suite = T.suite("tam-work defaults")

local SCRIPT = posix.realpath("tam-work")
local LUAJIT = os.getenv("LUAJIT") or "luajit"

suite.test("d1 defaults", function()
  local r, w = tam_work.resolve_paths(nil, nil, {}, "/h")
  T.eq({ r, w }, { "/h/Code/tamlinux/worktrees/coordination", "/h/Code/tamlinux" })
end)

suite.test("d2 workspace override", function()
  local r, w = tam_work.resolve_paths(nil, nil, { TAM_WORK_WORKSPACE = "/w" }, "/h")
  T.eq({ r, w }, { "/w/worktrees/coordination", "/w" })
end)

suite.test("d3 registry override", function()
  local r, w = tam_work.resolve_paths(nil, nil, { TAM_WORK_REGISTRY = "/r" }, "/h")
  T.eq({ r, w }, { "/r", "/h/Code/tamlinux" })
end)

suite.test("d4 both env overrides", function()
  local r, w = tam_work.resolve_paths(nil, nil, { TAM_WORK_REGISTRY = "/r", TAM_WORK_WORKSPACE = "/w" }, "/h")
  T.eq({ r, w }, { "/r", "/w" })
end)

suite.test("d5 flags win over env", function()
  local r, w = tam_work.resolve_paths("/fr", "/fw", { TAM_WORK_REGISTRY = "/r", TAM_WORK_WORKSPACE = "/w" }, "/h")
  T.eq({ r, w }, { "/fr", "/fw" })
end)

suite.test("d6 flag workspace and env registry", function()
  local r, w = tam_work.resolve_paths(nil, "/fw", { TAM_WORK_REGISTRY = "/r" }, "/h")
  T.eq({ r, w }, { "/r", "/fw" })
end)

suite.test("d7 empty env falls back to defaults", function()
  local r, w = tam_work.resolve_paths(nil, nil, { TAM_WORK_REGISTRY = "", TAM_WORK_WORKSPACE = "" }, "/h")
  T.eq({ r, w }, { "/h/Code/tamlinux/worktrees/coordination", "/h/Code/tamlinux" })
end)

suite.test("d8 tilde expansion under home", function()
  local r, w = tam_work.resolve_paths(nil, nil, { TAM_WORK_WORKSPACE = "~/ws" }, "/h")
  T.eq({ r, w }, { "/h/ws/worktrees/coordination", "/h/ws" })
end)

suite.test("d9 status no current claims", function()
  T.with_tempdir(function(tmp)
    local env = H.ambient_env()
    env.HOME = tmp
    env.TAM_WORK_REGISTRY = tmp .. "/register"
    env.TAM_WORK_WORKSPACE = nil
    env.TAM_WORK_OWNER = nil
    env.TAM_WORK_SESSION = nil
    local r = P.run({ LUAJIT, SCRIPT, "status" }, { env = env, clear_env = true, timeout = 30 })
    T.eq(r.code, 0)
    T.eq(r.stdout, "No current claims\n")
  end)
end)

suite.test("d10 release unknown id error", function()
  T.with_tempdir(function(tmp)
    local env = H.ambient_env()
    env.HOME = tmp
    env.TAM_WORK_REGISTRY = tmp .. "/register"
    env.TAM_WORK_WORKSPACE = nil
    env.TAM_WORK_OWNER = nil
    env.TAM_WORK_SESSION = nil
    local r = P.run({ LUAJIT, SCRIPT, "release", "nope", "--owner", "x", "--note", "y" },
      { env = env, clear_env = true, timeout = 30 })
    T.eq(r.code, 1)
    T.eq(r.stderr:sub(1, 10), "tam-work: ")
  end)
end)

return suite
