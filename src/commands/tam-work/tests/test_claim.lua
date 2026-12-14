-- Check conflict detection and simultaneous writers, using temporary registries.
local HOME = os.getenv("HOME") or ""
package.path = "../../../tests/lua/?.lua;../../../../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local posix = require("tam.posix")
local claim = assert(loadfile("tam-work"))()
local suite = T.suite("tam-work claim")

local SCRIPT = posix.realpath("tam-work")
local LUAJIT = os.getenv("LUAJIT") or "luajit"

local function with_reg(fn)
  T.with_tempdir(function(reg)
    local function add(ident, paths, observed)
      return claim.claim(reg, ident, "codex", paths, "/worktree/" .. ident, "test", observed)
    end
    fn(reg, add)
  end)
end

suite.test("equal and nested paths conflict but siblings do not", function()
  with_reg(function(_, add)
    add("first", { "tamlinux/desktop/shell" })
    for _, path in ipairs({ "tamlinux/desktop/shell", "tamlinux/desktop/shell/host/a.qml", "tamlinux/desktop" }) do
      H.raises_like(function() add("second", { path }) end, "overlap")
    end
    add("sibling", { "tamlinux/desktop/shell-other" })
    add("different-repo", { "config/desktop/shell" })
  end)
end)

suite.test("observation reserves scope without claiming acknowledgement", function()
  with_reg(function(_, add)
    T.eq(add("observed", { "tamlinux" }, true).status, "observed")
    H.raises_like(function() add("other", { "tamlinux/a" }) end, "overlap")
  end)
end)

suite.test("only owner releases and history remains", function()
  with_reg(function(reg, add)
    add("first", { "tamlinux/a" })
    H.raises_like(function() claim.release(reg, "first", "other", "test") end, "owner")
    claim.release(reg, "first", "codex", "complete")
    add("second", { "tamlinux/a" })
    T.eq(#claim.records(reg), 2)
  end)
end)

suite.test("invalid scope and id are rejected", function()
  with_reg(function(_, add)
    for _, path in ipairs({ "../escape", "/absolute", "", ".", "a/../../b" }) do
      H.raises_like(function() add("first", { path }) end, ".")
    end
    H.raises_like(function() add("../escape", { "a" }) end, ".")
  end)
end)

suite.test("bad record blocks new claim", function()
  with_reg(function(reg, add)
    H.write(reg .. "/bad.json", "{")
    H.raises_like(function() add("first", { "a" }) end, ".")
    T.ok(not H.exists(reg .. "/first.json"))
  end)
end)

suite.test("concurrent processes get only one claim", function()
  with_reg(function(reg)
    local env = H.ambient_env()
    for _, k in ipairs({ "TAM_WORK_SESSION", "CODEX_THREAD_ID", "CODEX_SESSION_ID", "CLAUDE_SESSION_ID" }) do
      env[k] = nil
    end
    local handles = {}
    for i = 0, 7 do
      handles[#handles + 1] = P.spawn({
        LUAJIT, SCRIPT, "--registry", reg, "claim", "writer-" .. i,
        "--owner", "codex", "--scope", "repo/file", "--worktree", "/tree-" .. i, "--note", "race",
      }, { env = env, clear_env = true })
    end
    local wins, overlaps = 0, 0
    for _, h in ipairs(handles) do
      local deadline = P.now() + 10
      while h:poll() == nil and P.now() < deadline do P.sleep(0.01) end
      local r = h:finish()
      if r.code == 0 then wins = wins + 1 end
      if r.stderr:find("overlap", 1, true) then overlaps = overlaps + 1 end
    end
    T.eq(wins, 1)
    T.eq(overlaps, 7)
    T.eq(#claim.records(reg), 1)
  end)
end)

return suite
