-- Exercise checkout leases and clone identity against disposable real Git repos.
local HOME = os.getenv("HOME") or ""
package.path = "../../../tests/lua/?.lua;../../../../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local json = require("tam.json")
local posix = require("tam.posix")
local work = assert(loadfile("tam-work"))()
local suite = T.suite("tam-work")

local SCRIPT = posix.realpath("tam-work")
local LUAJIT = os.getenv("LUAJIT") or "luajit"

local function with_repo(fn)
  T.with_tempdir(function(ws)
    local reg = ws .. "/register"
    local repo = ws .. "/example"
    H.mkdirp(repo)
    work.git(repo, { "init", "-q" })
    work.git(repo, { "config", "user.name", "Test" })
    work.git(repo, { "config", "user.email", "test@example.invalid" })
    H.write(repo .. "/a", "original\n")
    H.write(repo .. "/b", "original\n")
    work.git(repo, { "add", "a", "b" })
    work.git(repo, { "commit", "-qm", "baseline" })

    local function begin(opts)
      opts = opts or {}
      local exclusive = opts.exclusive
      if exclusive == nil then exclusive = (opts.scopes == nil) end
      return work.begin(reg, ws, opts.cwd or repo, "codex", opts.session or "s1",
        opts.scopes, "fix", { repo = opts.repo, id = opts.id, allow_dirty = opts.allow_dirty, exclusive = exclusive })
    end

    local function cli(args, opts)
      opts = opts or {}
      local env = H.ambient_env()
      env.TAM_WORK_OWNER = "codex"
      env.TAM_WORK_SESSION = opts.session or "s1"
      local argv = { LUAJIT, SCRIPT, "--registry", reg, "--workspace", ws }
      for _, a in ipairs(args) do argv[#argv + 1] = a end
      return P.run(argv, { cwd = opts.cwd or repo, env = env, clear_env = true, timeout = 30 })
    end

    local function clone(name)
      local root = ws .. "/clones/" .. name
      H.mkdirp(ws .. "/clones")
      work.git(ws, { "clone", "-q", repo, root })
      return root
    end

    fn({ ws = ws, reg = reg, repo = repo, begin = begin, cli = cli, clone = clone })
  end)
end

suite.test("default claim and idempotent resume preserve git", function()
  with_repo(function(f)
    local index = H.read(f.repo .. "/.git/index")
    local branch = work.git(f.repo, { "symbolic-ref", "HEAD" })
    local row, resumed = f.begin()
    T.eq(resumed, false)
    T.eq(row.scopes, { "example" })
    H.write(f.repo .. "/a", "ongoing\n")
    local r2, res2 = f.begin({ scopes = { "a" } })
    T.eq(res2, true)
    T.eq(r2.id, row.id)
    T.eq(H.read(f.repo .. "/.git/index"), index)
    T.eq(work.git(f.repo, { "symbolic-ref", "HEAD" }), branch)
  end)
end)

suite.test("disjoint files share checkout but overlaps and exclusive conflict", function()
  with_repo(function(f)
    local first = f.begin({ scopes = { "a" } })
    T.eq(first.mode, "shared")
    local second = f.begin({ session = "s2", scopes = { "b" } })
    T.eq(second.checkout, first.checkout)
    H.raises_like(function() f.begin({ session = "s3", scopes = { "a" } }) end, "overlap")
    H.raises_like(function() f.begin({ session = "s3" }) end, "checkout held by")
  end)
end)

suite.test("scope or exclusive is required", function()
  with_repo(function(f)
    H.raises_like(function() f.begin({ scopes = nil, exclusive = false }) end, "%-%-scope")
  end)
end)

suite.test("exclusive claim blocks shared neighbours", function()
  with_repo(function(f)
    f.begin()
    H.raises_like(function() f.begin({ session = "s2", scopes = { "b" } }) end, "held exclusively")
  end)
end)

suite.test("session grows and upgrades its own claim", function()
  with_repo(function(f)
    local row = f.begin({ scopes = { "a" } })
    H.write(f.repo .. "/a", "mine\n")
    local grown, resumed = f.begin({ scopes = { "b" } })
    T.eq(resumed, true)
    T.eq(grown.id, row.id)
    T.eq(grown.scopes, { "example/a", "example/b" })
    local neighbour = f.begin({ session = "s2", scopes = { "c" } })
    H.raises_like(function() f.begin({ exclusive = true }) end, "checkout held by")
    work.finish(f.reg, f.repo, "codex", "s2", "done", neighbour.id)
    local upgraded = f.begin({ exclusive = true })
    T.eq(upgraded.mode, "exclusive")
    local active = 0
    for _, r in ipairs(work.records(f.reg)) do if r.status == "active" then active = active + 1 end end
    T.eq(active, 1)
  end)
end)

suite.test("dirty preflight covers only requested paths", function()
  with_repo(function(f)
    f.begin({ scopes = { "a" } })
    H.write(f.repo .. "/a", "s1 in progress\n")
    H.write(f.repo .. "/stray", "unclaimed\n")
    f.begin({ session = "s2", scopes = { "b" } })
    H.raises_like(function() f.begin({ session = "s3", scopes = { "stray" } }) end, "existing changes in the requested paths: example/stray")
    local row = f.begin({ session = "s3", scopes = { "stray" }, allow_dirty = true })
    T.eq(row.dirty_at_start, true)
    H.mkdirp(f.repo .. "/fresh")
    H.write(f.repo .. "/fresh/x", "untracked directory\n")
    H.raises_like(function() f.begin({ session = "s4", scopes = { "fresh/x" } }) end, "example/fresh/x")
  end)
end)

suite.test("records without mode keep their meaning", function()
  with_repo(function(f)
    H.mkdirp(f.reg)
    for _, pair in ipairs({ { "whole", { "example" } }, { "paths", { "example/a" } } }) do
      work.write_record(f.reg, {
        id = pair[1], owner = "codex", session = pair[1], scopes = pair[2],
        checkout = f.repo, worktree = f.repo, repo = "example",
        note = "pre-mode", status = "active", created_at = "x",
      })
    end
    local recs = work.records(f.reg)
    T.eq(work.mode(recs[1]), "shared")
    T.eq(work.mode(recs[2]), "exclusive")
    work.release(f.reg, "whole", "codex", "done", "whole")
    f.begin({ session = "s2", scopes = { "b" } })
  end)
end)

suite.test("path limited commit leaves neighbour changes out", function()
  with_repo(function(f)
    f.begin({ scopes = { "a" } })
    f.begin({ session = "s2", scopes = { "b" } })
    H.write(f.repo .. "/a", "s1\n")
    H.write(f.repo .. "/b", "s2 staged\n")
    work.git(f.repo, { "add", "b" })
    work.git(f.repo, { "commit", "-qm", "s1 only", "--", "a" })
    T.eq(work.git(f.repo, { "show", "--name-only", "--format=", "HEAD" }), "a")
    T.eq(work.git(f.repo, { "diff", "--cached", "--name-only" }), "b")
  end)
end)

suite.test("cli begin names neighbours", function()
  with_repo(function(f)
    f.begin({ session = "s2", scopes = { "b" } })
    local r = f.cli({ "begin", "--scope", "a", "--note", "share" })
    T.eq(r.code, 0, r.stderr)
    T.contains(r.stdout, "Shared checkout; other sessions here:")
    T.contains(r.stdout, "example/b")
    T.contains(r.stdout, "shared]")
  end)
end)

suite.test("clone scopes share namespace but disjoint clones can work", function()
  with_repo(function(f)
    local clone = f.clone("codex-example")
    f.begin({ scopes = { "a" } })
    H.raises_like(function() f.begin({ session = "s2", scopes = { "a" }, cwd = clone }) end, "overlap")
    local row = f.begin({ session = "s2", scopes = { "b" }, cwd = clone })
    T.eq(row.scopes, { "example/b" })
    T.eq(row.checkout, clone)
  end)
end)

suite.test("worktree and checkout symlink are inferred", function()
  with_repo(function(f)
    local tree = f.ws .. "/trees/task"
    work.git(f.repo, { "worktree", "add", "-qb", "task", tree })
    local row = f.begin({ cwd = tree, scopes = { "a" } })
    T.eq(row.scopes, { "example/a" })
    local alias = f.ws .. "/alias"
    H.symlink(tree, alias)
    H.raises_like(function() f.begin({ session = "s2", cwd = alias }) end, "checkout held")
  end)
end)

suite.test("workspace root clone does not create a new scope namespace", function()
  with_repo(function(f)
    local clone = f.ws .. "/example-copy"
    work.git(f.ws, { "clone", "-q", f.repo, clone })
    f.begin({ scopes = { "a" } })
    H.raises_like(function() f.begin({ session = "s2", cwd = clone, scopes = { "a" } }) end, "overlap")
    local row = f.begin({ session = "s2", cwd = clone, scopes = { "b" } })
    T.eq(row.scopes, { "example/b" })
  end)
end)

suite.test("dirty checkout requires acknowledgement and is preserved", function()
  with_repo(function(f)
    H.write(f.repo .. "/a", "someone else's work\n")
    H.raises_like(function() f.begin() end, "existing changes")
    T.eq(work.records(f.reg), {})
    local row = f.begin({ allow_dirty = true })
    T.eq(row.dirty_at_start, true)
    T.eq(H.read(f.repo .. "/a"), "someone else's work\n")
  end)
end)

suite.test("finish checks session and leaves uncommitted work", function()
  with_repo(function(f)
    local row = f.begin()
    H.write(f.repo .. "/a", "unfinished\n")
    H.raises_like(function() work.finish(f.reg, f.repo, "codex", "s2", "done", row.id) end, "unique claim")
    H.raises_like(function() work.release(f.reg, row.id, "codex", "wrong") end, "session")
    local released = work.finish(f.reg, f.repo, "codex", "s1", "accepted")
    T.eq(released.status, "released")
    T.eq(H.read(f.repo .. "/a"), "unfinished\n")
    f.begin({ session = "s2", allow_dirty = true })
  end)
end)

suite.test("legacy checkout reservation cannot be adopted by tool name", function()
  with_repo(function(f)
    local old = work.claim(f.reg, "old", "codex", { "example/a" }, f.repo, "older session")
    T.eq(old.session, nil)
    H.raises_like(function() f.begin({ scopes = { "b" } }) end, "legacy/see note")
    work.release(f.reg, "old", "codex", "explicit handoff")
    f.begin({ scopes = { "b" } })
  end)
end)

suite.test("status is current only with explicit json history", function()
  with_repo(function(f)
    local row = f.begin()
    work.finish(f.reg, f.repo, "codex", "s1", "accepted")
    local r = f.cli({ "status" })
    T.eq(r.code, 0, r.stderr)
    T.not_contains(r.stdout, row.id)
    local rows = json.decode(f.cli({ "status", "--all", "--json" }).stdout)
    T.eq(rows[1].id, row.id)
    T.eq(json.decode(f.cli({ "status", "--json" }).stdout), {})
  end)
end)

suite.test("claim race gives each path exactly one writer", function()
  with_repo(function(f)
    local handles = {}
    for i = 0, 7 do
      local env = H.ambient_env()
      env.TAM_WORK_OWNER = "codex"
      env.TAM_WORK_SESSION = "s" .. i
      handles[#handles + 1] = P.spawn({
        LUAJIT, SCRIPT, "--registry", f.reg, "--workspace", f.ws,
        "begin", "--scope", (i % 2 == 1) and "a" or "b", "--note", "race",
      }, { cwd = f.repo, env = env, clear_env = true })
    end
    local wins, overlaps = 0, 0
    for _, h in ipairs(handles) do
      local deadline = P.now() + 15
      while h:poll() == nil and P.now() < deadline do P.sleep(0.01) end
      local r = h:finish()
      if r.code == 0 then wins = wins + 1 end
      if r.stderr:find("overlap", 1, true) then overlaps = overlaps + 1 end
    end
    T.eq(wins, 2)
    T.eq(overlaps, 6)
    local scopes = {}
    for _, r in ipairs(work.records(f.reg)) do
      for _, s in ipairs(r.scopes) do scopes[#scopes + 1] = s end
    end
    table.sort(scopes)
    T.eq(scopes, { "example/a", "example/b" })
  end)
end)

suite.test("scope escape and symlink aliases", function()
  with_repo(function(f)
    local outside = f.ws .. "/outside"
    H.mkdirp(outside)
    H.symlink(outside, f.repo .. "/escape")
    H.symlink("a", f.repo .. "/alias")
    H.symlink(".git", f.repo .. "/metadata")
    for _, val in ipairs({ "../outside", "/absolute", ".git/index", "escape/file", "metadata/index" }) do
      H.raises_like(function() work.local_scopes(f.repo, "example", { val }) end, ".")
    end
    T.eq(work.local_scopes(f.repo, "example", { "alias" }), { "example/a", "example/alias" })
  end)
end)

suite.test("mismatched clone origin cannot override repo identity", function()
  with_repo(function(f)
    local clone = f.clone("clone")
    work.git(clone, { "remote", "set-url", "origin", "https://example.invalid/other.git" })
    H.raises_like(function() f.begin({ cwd = clone, repo = "example" }) end, "origin does not match")
  end)
end)

suite.test("remote url forms map to same repository", function()
  with_repo(function(f)
    local clone = f.clone("clone")
    work.git(f.repo, { "remote", "add", "origin", "git@example.invalid:team/example.git" })
    work.git(clone, { "remote", "set-url", "origin", "https://example.invalid/team/example.git" })
    local row = f.begin({ cwd = clone })
    T.eq(row.repo, "example")
  end)
end)

suite.test("session identity requires real session or explicit label", function()
  H.raises_like(function() work.identity("claude", nil, {}) end, "session identity required")
  local o, s = work.identity("claude", "fix-session", {})
  T.eq({ o, s }, { "claude", "fix-session" })
  o, s = work.identity(nil, nil, { CODEX_THREAD_ID = "thread" })
  T.eq({ o, s }, { "codex", "thread" })
end)

suite.test("additional claims require explicit finish id", function()
  with_repo(function(f)
    local first = f.begin({ scopes = { "a" } })
    local second = f.begin({ scopes = { "b" }, id = "second" })
    H.raises_like(function() work.finish(f.reg, f.repo, "codex", "s1", "done") end, "unique claim")
    work.finish(f.reg, f.repo, "codex", "s1", "done", first.id)
    f.begin({ session = "s2", scopes = { "a" } })
    H.raises_like(function() f.begin({ session = "s3", scopes = { "b" } }) end, "overlap")
    work.finish(f.reg, f.repo, "codex", "s1", "done", second.id)
    f.begin({ session = "s3", scopes = { "b" } })
  end)
end)

return suite
