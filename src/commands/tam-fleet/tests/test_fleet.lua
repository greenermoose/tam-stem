-- Unit tests for tam-fleet.
local HOME = os.getenv("HOME") or ""
package.path = "../../../tests/lua/?.lua;../../../../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local ffi = require("ffi")
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local json = require("tam.json")
local posix = require("tam.posix")
local fleet_mod = assert(loadfile("tam-fleet"))()
local suite = T.suite("tam-fleet")

local function git(root, ...)
  local argv = { "git", "-C", root, ... }
  local r = P.run(argv, { timeout = 30 })
  T.eq(r.code, 0, r.stderr)
  return (r.stdout:gsub("%s+$", ""))
end

local function raises_fleet(fn, pat)
  local ok, err = pcall(fn)
  T.ok(not ok, "expected FleetError matching " .. tostring(pat))
  local msg = type(err) == "table" and err.message or tostring(err)
  if pat then H.match(msg, pat) end
end

local function with_fixture(fn)
  local orig_hooks = {
    hostname = fleet_mod.hooks.hostname,
    user = fleet_mod.hooks.user,
    home = fleet_mod.hooks.home,
    run = fleet_mod.hooks.run,
  }
  T.with_tempdir(function(root)
    local config = root .. "/config"
    local registry = root .. "/registry"
    for _, dir in ipairs({ config, registry }) do
      H.mkdirp(dir)
      git(dir, "init", "-q")
      git(dir, "config", "user.name", "Fixture")
      git(dir, "config", "user.email", "fixture@example.invalid")
    end
    H.mkdirp(config .. "/fleet")
    H.mkdirp(config .. "/system")
    H.write(config .. "/fleet/capabilities.json", '["desktop-common"]')
    H.write(config .. "/hardware.md", "# Test hardware")
    H.write(config .. "/system/MANIFEST", "# shared\n")
    H.write(registry .. "/README-systems", "# Fleet\n\n" .. fleet_mod.BEGIN .. "\n" .. fleet_mod.END .. "\n")

    local fl = fleet_mod.new(config, registry)
    for _, name in ipairs({ "alpha", "beta" }) do
      fl:register(name, "tester", "test machine", "hardware.md", { "desktop-common" }, "x86_64-linux", "/home/tester")
    end
    local function commit_all()
      for _, dir in ipairs({ config, registry }) do
        git(dir, "add", "--all")
        git(dir, "commit", "-qm", "fixture", "--allow-empty")
      end
    end
    commit_all()

    local function observed_run(argv, cwd)
      if argv[1] == "pacman" then return "package-" .. argv[2] end
      return orig_hooks.run(argv, cwd)
    end

    local ok, err = pcall(fn, {
      root = root, config = config, registry = registry, fleet = fl,
      commit = commit_all, observed_run = observed_run, orig_hooks = orig_hooks,
    })
    fleet_mod.hooks.hostname = orig_hooks.hostname
    fleet_mod.hooks.user = orig_hooks.user
    fleet_mod.hooks.home = orig_hooks.home
    fleet_mod.hooks.run = orig_hooks.run
    if not ok then error(err, 0) end
  end)
end

suite.test("register is explicit and does not clone other hosts", function()
  with_fixture(function(f)
    local root = f.config .. "/fleet/hosts/beta"
    T.eq(H.listdir(root .. "/system"), { "MANIFEST" })
    T.ok(not H.exists(root .. "/state"))
    T.eq(H.listdir(root), { "host.json", "system" })
    f.fleet:check()
  end)
end)

suite.test("rejects malformed capability catalog", function()
  with_fixture(function(f)
    local path = f.config .. "/fleet/capabilities.json"
    for _, raw in ipairs({ '{"desktop-common": true}', '["desktop-common", "desktop-common"]', '["../bad"]', '[1]' }) do
      H.write(path, raw)
      raises_fleet(function() fleet_mod.new(f.config, f.registry) end, "unique capability names")
    end
  end)
end)

suite.test("check rejects unknown capability in existing host", function()
  with_fixture(function(f)
    local path = f.config .. "/fleet/hosts/alpha/host.json"
    local host = json.decode(H.read(path))
    host.capabilities[#host.capabilities + 1] = "unreviewed"
    H.write(path, json.encode(host))
    raises_fleet(function() f.fleet:check() end, "unknown capability: unreviewed")
  end)
end)

suite.test("repeat registration preserves existing identity", function()
  with_fixture(function(f)
    raises_fleet(function()
      f.fleet:register("alpha", "tester", "replacement", "hardware.md", {}, "x86_64-linux", nil)
    end, "already registered")
  end)
end)

suite.test("rejects traversal before any writes", function()
  with_fixture(function(f)
    for _, name in ipairs({ "../escape", "Alpha", "a/b", "-bad", "two.names" }) do
      raises_fleet(function()
        f.fleet:register(name, "tester", "bad", "hardware.md", {}, "x86_64-linux", nil)
      end)
    end
    T.ok(not H.exists(f.root .. "/escape"))
  end)
end)

suite.test("rejects unknown capability without partial registration", function()
  with_fixture(function(f)
    raises_fleet(function()
      f.fleet:register("gamma", "tester", "test", "hardware.md", { "unreviewed" }, "x86_64-linux", nil)
    end, "unknown capability")
    T.ok(not H.exists(f.config .. "/fleet/hosts/gamma"))
  end)
end)

suite.test("rejects mismatched filename id and hostname", function()
  with_fixture(function(f)
    local path = f.registry .. "/alpha.md"
    H.write(path, (H.read(path):gsub('id = "alpha"', 'id = "beta"')))
    raises_fleet(function() f.fleet:check() end, "agree uniquely")
  end)
end)

suite.test("detects missing active profile", function()
  with_fixture(function(f)
    local path = f.registry .. "/alpha.md"
    H.write(path, (H.read(path):gsub('status = "planned"', 'status = "active"')))
    posix.rename(f.config .. "/fleet/hosts/alpha", f.config .. "/alpha-away")
    raises_fleet(function() f.fleet:check() end, "missing host directory")
  end)
end)

suite.test("detects orphan host and missing hardware", function()
  with_fixture(function(f)
    H.mkdirp(f.config .. "/fleet/hosts/orphan")
    raises_fleet(function() f.fleet:check() end, "without registry")
    H.rmtree(f.config .. "/fleet/hosts/orphan")
    H.unlink(f.config .. "/hardware.md")
    raises_fleet(function() f.fleet:check() end, "missing local hardware")
  end)
end)

suite.test("detects broken local link", function()
  with_fixture(function(f)
    local path = f.registry .. "/alpha.md"
    H.write(path, H.read(path) .. "\n[missing](missing.md)\n")
    raises_fleet(function() f.fleet:check() end, "missing linked page")
  end)
end)

suite.test("stale index fails and index repairs only generated block", function()
  with_fixture(function(f)
    local path = f.registry .. "/alpha.md"
    H.write(path, (H.read(path):gsub('role = "test machine"', 'role = "new role"')))
    raises_fleet(function() f.fleet:check() end, "index is stale")
    f.fleet:index()
    f.fleet:check()
    T.eq(H.read(f.registry .. "/README-systems"):sub(1, 9), "# Fleet\n\n")
  end)
end)

suite.test("cross host capture is refused before observation", function()
  with_fixture(function(f)
    local called = false
    fleet_mod.hooks.hostname = function() return "beta" end
    fleet_mod.hooks.run = function() called = true; return "" end
    raises_fleet(function() f.fleet:capture("alpha") end, "capture refused")
    T.ok(not called)
  end)
end)

suite.test("captures from both hosts never write shared or neighbor state", function()
  with_fixture(function(f)
    local shared = H.read(f.config .. "/system/MANIFEST")
    fleet_mod.hooks.run = f.observed_run
    fleet_mod.hooks.home = function() return f.root end
    fleet_mod.hooks.hostname = function() return "alpha" end
    f.fleet:capture("alpha")
    local alpha = {}
    for _, name in ipairs(H.listdir(f.config .. "/fleet/hosts/alpha/state")) do
      alpha[name] = H.read(f.config .. "/fleet/hosts/alpha/state/" .. name)
    end
    fleet_mod.hooks.hostname = function() return "beta" end
    f.fleet:capture("beta")
    local alpha_after = {}
    for _, name in ipairs(H.listdir(f.config .. "/fleet/hosts/alpha/state")) do
      alpha_after[name] = H.read(f.config .. "/fleet/hosts/alpha/state/" .. name)
    end
    T.eq(alpha_after, alpha)
    T.eq(H.read(f.config .. "/system/MANIFEST"), shared)
    T.ok(not H.exists(f.config .. "/system/bom.json"))
    T.eq(json.decode(H.read(f.config .. "/fleet/hosts/beta/state/bom.json")).hostname, "beta")
  end)
end)

suite.test("capture reads source install manifest and plugins directly", function()
  with_fixture(function(f)
    local plugins_dir = f.root .. "/source-plugins"
    H.mkdirp(plugins_dir .. "/fred.clock")
    H.write(plugins_dir .. "/fred.clock/manifest.json", json.encode({ id = "fred.clock", version = "2.1.0" }))
    H.mkdirp(plugins_dir .. "/fred.keyboard")
    H.write(plugins_dir .. "/fred.keyboard/manifest.json", json.encode({ id = "fred.keyboard", version = "2.0.5" }))
    local active_file = f.root .. "/active.json"
    local digest = "b0c40180bca48149ea7d9c1b208242799d46f381ac91fb624100bb28148c4255"
    H.write(active_file, json.encode({ current = digest }))
    local manifests_dir = f.root .. "/manifests"
    H.mkdirp(manifests_dir)
    local comps = {
      libtam = "4b10a2ef74cc1adcb32f975b83841470c6f180dc",
      tam = "7180c3ba44166645ded74909561c6ffbdc3b70ff",
      tamlinux = "947c81574f9b759f6325e8065821dd0ba28ec670",
    }
    H.write(manifests_dir .. "/" .. digest .. ".json", json.encode({ components = comps }))
    local version_file = f.root .. "/VERSION"
    H.write(version_file, "0.6.37\n")

    local env_keys = {
      TAMLINUX_PLUGINS_DIR = plugins_dir,
      TAMLINUX_ACTIVE_JSON = active_file,
      TAMLINUX_MANIFESTS_DIR = manifests_dir,
      TAMLINUX_CURRENT_VERSION = version_file,
    }
    local saved = {}
    for k, v in pairs(env_keys) do
      saved[k] = os.getenv(k)
      ffi.C.setenv(k, v, 1)
    end
    fleet_mod.hooks.run = f.observed_run
    fleet_mod.hooks.home = function() return f.root end
    fleet_mod.hooks.hostname = function() return "alpha" end
    local ok, err = pcall(function() f.fleet:capture("alpha") end)
    for k in pairs(env_keys) do
      if saved[k] then ffi.C.setenv(k, saved[k], 1) else ffi.C.unsetenv(k) end
    end
    if not ok then error(err, 0) end

    local bom = json.decode(H.read(f.config .. "/fleet/hosts/alpha/state/bom.json"))
    T.eq(bom.hostname, "alpha")
    T.eq(bom.components.plugins, { ["fred.clock"] = "2.1.0", ["fred.keyboard"] = "2.0.5" })
    T.eq(bom.components.shell, { commit = "947c81574f9b759f6325e8065821dd0ba28ec670" })
    T.eq(bom.components.tamlinux, {
      backend = "source-install",
      components = comps,
      manifest = digest,
      version = "0.6.37",
    })
  end)
end)

suite.test("capture preserves uncommitted state", function()
  with_fixture(function(f)
    local state = f.config .. "/fleet/hosts/alpha/state"
    H.mkdirp(state)
    H.write(state .. "/bom.json", "user edits")
    fleet_mod.hooks.hostname = function() return "alpha" end
    raises_fleet(function() f.fleet:capture("alpha") end, "local edits")
    T.eq(H.read(state .. "/bom.json"), "user edits")
  end)
end)

suite.test("symlinked state cannot overwrite neighbor", function()
  with_fixture(function(f)
    H.mkdirp(f.config .. "/fleet/hosts/beta/state")
    H.symlink("../beta/state", f.config .. "/fleet/hosts/alpha/state")
    f.commit()
    fleet_mod.hooks.hostname = function() return "alpha" end
    fleet_mod.hooks.run = f.observed_run
    fleet_mod.hooks.home = function() return f.root end
    raises_fleet(function() f.fleet:capture("alpha") end, "symlink destination")
    T.eq(H.listdir(f.config .. "/fleet/hosts/beta/state"), {})
  end)
end)

suite.test("root union and capability opt-in", function()
  with_fixture(function(f)
    local root = f.config .. "/fleet/hosts/alpha/system"
    H.mkdirp(root .. "/etc")
    H.write(root .. "/etc/example", "host only\n")
    H.write(root .. "/MANIFEST", "/etc/example 640\n")
    T.eq(f.fleet:root_files("alpha"), { { root .. "/etc/example", "/etc/example", tonumber("640", 8) } })
    T.eq(f.fleet:root_files("beta"), {})
    local frag = root .. "/capabilities/optional/MANIFEST"
    H.mkdirp(posix.dirname(frag))
    H.write(frag, "/etc/missing 644\n")
    T.eq(#f.fleet:root_files("alpha"), 1)
  end)
end)

suite.test("root traversal and duplicate are refused", function()
  with_fixture(function(f)
    local root = f.config .. "/fleet/hosts/alpha/system"
    H.write(root .. "/MANIFEST", "/../etc/passwd 644\n")
    raises_fleet(function() f.fleet:root_files("alpha") end, "invalid root target")
    H.mkdirp(root .. "/etc")
    H.write(root .. "/etc/example", "host")
    H.write(root .. "/MANIFEST", "/etc/example 644\n/etc/example 755\n")
    raises_fleet(function() f.fleet:root_files("alpha") end, "duplicate root target")
  end)
end)

suite.test("failed reconciliation never marks machine current", function()
  with_fixture(function(f)
    local before = H.read(f.registry .. "/alpha.md")
    local index = H.read(f.registry .. "/README-systems")
    fleet_mod.hooks.hostname = function() return "alpha" end
    local calls = 0
    f.fleet.check = function()
      calls = calls + 1
      if calls == 2 then error({ fleet_error = true, message = "not installed" }, 0) end
    end
    raises_fleet(function() f.fleet:reconcile("alpha") end, "not installed")
    T.eq(H.read(f.registry .. "/alpha.md"), before)
    T.eq(H.read(f.registry .. "/README-systems"), index)
    T.ok(not H.exists(f.config .. "/fleet/hosts/alpha/state/reconciliation.json"))
  end)
end)

suite.test("successful fixture reconciliation commits only host paths", function()
  with_fixture(function(f)
    H.write(f.config .. "/unrelated", "neighbor work")
    fleet_mod.hooks.hostname = function() return "alpha" end
    fleet_mod.hooks.run = f.observed_run
    fleet_mod.hooks.home = function() return f.root end
    f.fleet.check = function() end
    f.fleet:reconcile("alpha", true)
    local recs = f.fleet:records()
    T.ok(recs.alpha.last_reconciled ~= nil)
    T.eq(recs.alpha.status, "active")
    T.eq(recs.beta.status, "planned")
    T.contains(git(f.config, "status", "--short"), "?? unrelated")
    T.not_contains(git(f.config, "show", "--format=", "--name-only", "HEAD"), "unrelated")
    T.ok(not H.exists(f.config .. "/fleet/hosts/beta/state"))
  end)
end)

suite.test("writer lock refuses concurrent capture", function()
  with_fixture(function(f)
    f.fleet:with_lock(function()
      raises_fleet(function()
        f.fleet:with_lock(function() error("second writer acquired lock") end)
      end, "another fleet writer")
    end)
  end)
end)

return suite
