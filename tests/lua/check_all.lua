local H = require("harness")
local P = require("tam_test.process")
local M = {}

local session_prefixes = { "TAMLINUX_", "TAM_PANE_", "HYPRLAND_", "WAYLAND_", "QT_", "QML",
  "SWAY", "WLR_", "XDG_SESSION_" }
local session_names = { DISPLAY = true, XAUTHORITY = true, XDG_CURRENT_DESKTOP = true,
  XDG_SEAT = true, XDG_VTNR = true, I3SOCK = true }
local priorities = { test_journal = 0, ["tam-monitor"] = 1, test_theme_ownership = 2,
  ["tam-shell"] = 3, ["tam-theme-set"] = 4, test_panel_models = 5,
  ["check-theme"] = 6, ["check-panels"] = 7 }
local compositor = { ["check-panels"] = true, ["check-theme"] = true,
  test_start_menu = true, test_menu_jsonc = true }

function M.clean_environment(environ, proofs)
  local env = {}
  for name, value in pairs(environ) do
    local omit = session_names[name]
    for _, prefix in ipairs(session_prefixes) do
      if name:sub(1, #prefix) == prefix then omit = true; break end
    end
    if not omit then env[name] = value end
  end
  if proofs then
    env.TAMLINUX_GTK_PROOF = "1"
    env.TAMLINUX_DCONF_PROOF = "1"
  end
  return env
end

function M.parse_skips(output)
  local skips, count = {}, 0
  for _, line in ipairs(H.splitlines(output)) do
    local reason = line:match("%.%.%. skipped '(.+)'$") or line:match('%.%.%. skipped "(.+)"$')
    if reason then skips[#skips + 1] = reason end
    if line:match("^OK %(") or line:match("^FAILED %(") then
      count = count + (tonumber(line:match("skipped=(%d+)")) or 0)
    end
  end
  while #skips < count do skips[#skips + 1] = "reason not shown" end
  return skips
end

local function checked(argv, opts)
  local r = P.run(argv, opts)
  assert(r.code == 0, table.concat(argv, " ") .. ": " .. r.stderr .. r.stdout)
  return r.stdout
end

function M.clean_clone(repo, revision, parent)
  local full = checked({ "git", "-C", repo, "rev-parse", "--verify", "--end-of-options",
    revision .. "^{commit}" }):match("^(%x+)")
  local clone = parent .. "/tamlinux"
  checked({ "git", "clone", "-q", "--shared", "--no-checkout", repo, clone }, { timeout = 120 })
  checked({ "git", "-C", clone, "-c", "advice.detachedHead=false", "checkout", "-q", full },
    { timeout = 120 })
  return clone, full
end

local function usable(prefix, env)
  if not prefix or prefix == "" then return false end
  if not (H.isfile(prefix .. "/include/tam.h")
      and H.isfile(prefix .. "/lib/pkgconfig/libtam-display.pc")
      and H.isfile(prefix .. "/lib/pkgconfig/libtam-display-session.pc")) then
    return false
  end
  local check_env = {}
  for k, v in pairs(env or {}) do check_env[k] = v end
  check_env.PKG_CONFIG_PATH = prefix .. "/lib/pkgconfig"
    .. (check_env.PKG_CONFIG_PATH and ":" .. check_env.PKG_CONFIG_PATH or "")
  local r = P.run({ "pkg-config", "--atleast-version=0.4.1", "libtam-display-session" },
    { env = check_env, clear_env = true })
  return r.code == 0
end

local function cpu_count()
  return tonumber(P.run({ "nproc" }).stdout) or 1
end

function M.prepare_libtam(repo, clone, parent, env)
  if usable(env.LIBTAM_PREFIX, env) then return env.LIBTAM_PREFIX end
  local pkg = P.run({ "pkg-config", "--variable=prefix", "libtam-display-session" },
    { env = env, clear_env = true })
  if pkg.code == 0 and usable(pkg.stdout:gsub("%s+$", ""), env) then return end
  local sibling = repo .. "/../libtam"
  local pin
  local f = io.open(clone .. "/components.lock", "r")
  if f then
    for line in f:lines() do
      pin = line:match("^libtam%s+(%x+)%s*$")
      if pin then break end
    end
    f:close()
  end
  if not pin and H.exists(sibling .. "/.git") then
    pin = checked({ "git", "-C", sibling, "rev-parse", "--verify", "HEAD^{commit}" }):match("^(%x+)")
  end
  if not pin then return end
  local arch = checked({ "uname", "-m" }):gsub("%s+$", "")
  local key = checked({ "sha256sum" }, { stdin = table.concat({ "v2", "libtam", pin, arch }, "\0") }):sub(1, 16)
  local cache = repo .. "/scratch/source-install/cache/libtam/" .. key
  if usable(cache, env) then return cache end
  if not H.exists(sibling .. "/.git") then return end
  local src, prefix = parent .. "/libtam-src", parent .. "/libtam"
  H.mkdirp(src)
  local archive = parent .. "/libtam.tar"
  checked({ "git", "-C", sibling, "archive", "-o", archive, pin })
  checked({ "tar", "-xf", archive, "-C", src })
  checked({ "make", "-C", src, "-j" .. cpu_count(), "install", "install-display",
    "install-session", "PREFIX=" .. prefix }, { env = env, clear_env = true, timeout = 300 })
  if usable(prefix, env) then return prefix end
end

-- Copy one committed folder of the checkout beside this one to the same place
-- beside the clean clone. Says whether there was a checkout to copy from.
local function copy_sibling(repo, parent, name, folder)
  local sibling, beside = repo .. "/../" .. name, parent .. "/" .. name
  if not H.exists(sibling .. "/.git") then return false end
  H.mkdirp(beside)
  local archive = parent .. "/" .. name .. "-beside.tar"
  checked({ "git", "-C", sibling, "archive", "-o", archive, "HEAD", folder })
  checked({ "tar", "-xf", archive, "-C", beside })
  return true
end

-- The browser tests run commands that tam-twig owns. Without a tam-twig
-- checkout they are skipped.
function M.prepare_twig(repo, parent)
  return copy_sibling(repo, parent, "tam-twig", "src/commands")
end

-- The tests and commands load the shared tam.* Lua modules from a libtam
-- checkout beside this one, so put one beside the clean clone.
function M.prepare_lua(repo, parent)
  if copy_sibling(repo, parent, "libtam", "lua") then return end
  local beside = parent .. "/libtam"
  H.mkdirp(beside)
  local home = os.getenv("HOME") or ""
  for _, installed in ipairs({ home .. "/.local/share/tamlinux/lua", "/usr/share/tamlinux/lua" }) do
    if H.isfile(installed .. "/tam/json.lua") then
      checked({ "cp", "-r", installed, beside .. "/lua" })
      return
    end
  end
end

local function discover(clone, lua_bin)
  local units = {}
  local function add(kind, name, path, argv)
    units[#units + 1] = { kind = kind, name = name, path = path, argv = argv }
  end
  local function paths(...)
    local entries = H.splitlines(checked({ "find", ... }))
    table.sort(entries)
    return entries
  end
  for _, path in ipairs(paths(clone .. "/tests", "-maxdepth", "1", "-name", "test_*.lua")) do
    local name = path:match("/([^/]+)%.lua$")
    add("desktop", name, clone, { lua_bin, "tests/run.lua", "tests/" .. name .. ".lua" })
  end
  for _, name in ipairs({ "check-panels", "check-theme" }) do
    if H.isfile(clone .. "/tests/" .. name) then add("check", name, clone, { "tests/" .. name }) end
  end
  for _, path in ipairs(paths(clone .. "/src/commands", "-mindepth", "2", "-maxdepth", "2", "-name", "Makefile")) do
    local folder = path:match("^(.*)/Makefile$")
    add("command", folder:match("/([^/]+)$"), folder, { "make", "check", "LUA=" .. lua_bin })
  end
  return units
end

local function execute(units, env, jobs)
  local pending, results, active = {}, {}, {}
  local journal_pending, compositor_busy = false, false
  for i, unit in ipairs(units) do
    pending[i] = i
    if unit.kind == "desktop" and unit.name == "test_journal" then journal_pending = true end
  end
  if jobs > 1 then
    table.sort(pending, function(a, b)
      local x, y = priorities[units[a].name] or 100, priorities[units[b].name] or 100
      if x == y then return a < b end
      return x < y
    end)
  end
  local ok, err = pcall(function()
    while #pending + #active > 0 do
      local cursor = 1
      while #active < jobs and cursor <= #pending do
        local i = pending[cursor]
        local unit = units[i]
        local deferred = jobs > 1 and journal_pending and unit.name == "tam-launch-journal"
        if deferred or (compositor_busy and compositor[unit.name]) then
          cursor = cursor + 1
        else
          table.remove(pending, cursor)
          local handle = P.spawn(unit.argv, { cwd = unit.path, env = env, clear_env = true, merge_stderr = true })
          active[#active + 1] = { i = i, handle = handle, started = P.now() }
          if compositor[unit.name] then compositor_busy = true end
        end
      end
      for j = #active, 1, -1 do
        local job = active[j]
        local code = job.handle:poll()
        local elapsed = P.now() - job.started
        local expired = code == nil and elapsed >= 300
        if code ~= nil or expired then
          table.remove(active, j)
          local data = job.handle:finish()
          local unit, text = units[job.i], data.stdout .. data.stderr
          if expired then text = text .. "\nstopped after 300 seconds\n" end
          local tail = {}
          if code ~= 0 then
            local lines = H.splitlines(text)
            for k = math.max(1, #lines - 11), #lines do tail[#tail + 1] = lines[k] end
            print(("[%d/%d] FAILED %s %s"):format(job.i, #units, unit.kind, unit.name))
            io.stdout:flush()
          end
          results[job.i] = { kind = unit.kind, name = unit.name, result = expired and "timeout" or code,
            seconds = math.floor(elapsed * 10 + 0.5) / 10, skips = M.parse_skips(text), tail = tail }
          if unit.kind == "desktop" and unit.name == "test_journal" then journal_pending = false end
          if compositor[unit.name] then compositor_busy = false end
        end
      end
      if #active > 0 then P.sleep(0.01) end
    end
  end)
  for _, job in ipairs(active) do job.handle:finish() end
  if not ok then error(err, 0) end
  return results
end

-- systemd writes the journal entry of a crash from its own unit. The kernel
-- hands the crash over before the parent sees the exit, so once no such unit
-- is left, every crash of this run has its entry.
local function await_core_dumps()
  local deadline = P.now() + 30
  while P.now() < deadline do
    local r = P.run({ "systemctl", "list-units", "--no-legend", "--plain", "--state=active,activating,deactivating",
      "systemd-coredump@*.service" }, { timeout = 10 })
    if r.code ~= 0 or not r.stdout:find("%S") then return end
    P.sleep(0.05)
  end
end

local function core_dumps(epoch)
  await_core_dumps()
  local message = "MESSAGE_ID=fc2e22bc6ee647b6b90729ab34a250b1"
  local result = P.run({ "journalctl", "--no-pager", "-o", "json", "--since=@" .. epoch, message }, { timeout = 30 })
  if result.code ~= 0 then return H.NULL, H.NULL end
  local cgroup = P.read("/proc/self/cgroup"):match("::([^\n]+)") or ""
  local ours, elsewhere = {}, {}
  for _, line in ipairs(H.splitlines(result.stdout)) do
    local entry = H.json_decode(line)
    local target = entry.COREDUMP_CGROUP == cgroup and ours or elsewhere
    target[#target + 1] = { pid = entry.COREDUMP_PID or H.NULL, exe = entry.COREDUMP_EXE or H.NULL,
      signal = entry.COREDUMP_SIGNAL_NAME or H.NULL }
  end
  return ours, elsewhere
end

local function summarize(report)
  local failed, skips = 0, {}
  for _, unit in ipairs(report.units) do
    if unit.result ~= 0 then failed = failed + 1 end
    for _, reason in ipairs(unit.skips) do
      local label = unit.name .. ": " .. reason
      skips[label] = (skips[label] or 0) + 1
    end
  end
  print(("\nrevision %s\n%d units, %d failed, %.0f seconds"):format(
    report.revision, #report.units, failed, report.seconds))
  for _, unit in ipairs(report.units) do
    if unit.result ~= 0 then
      print(("\nFAILED %s %s (%s)"):format(unit.kind, unit.name, tostring(unit.result)))
      for _, line in ipairs(unit.tail) do print("  " .. line) end
    end
  end
  local labels, total = {}, 0
  for label, count in pairs(skips) do labels[#labels + 1] = label; total = total + count end
  table.sort(labels)
  if total > 0 then
    print(("\nskipped %d:"):format(total))
    for _, label in ipairs(labels) do print(("  %d in %s"):format(skips[label], label)) end
  end
  if report.coreDumps == H.NULL then
    print("\ncore dumps: unknown, the journal could not be read")
  else
    print(("\ncore dumps left by this run: %d"):format(#report.coreDumps))
    for _, core in ipairs(report.coreDumps) do
      print(("  %s %s (PID %s)"):format(tostring(core.signal), tostring(core.exe), tostring(core.pid)))
    end
    if #report.coreDumpsElsewhere > 0 then
      print(("core dumps elsewhere on this machine meanwhile: %d"):format(#report.coreDumpsElsewhere))
    end
  end
  print(report.passed and "PASSED" or "NOT PASSED")
end

function M.main(repo, args)
  local opts = { rev = "HEAD", jobs = cpu_count(), proofs = false }
  local i = 1
  while i <= #args do
    local key, value = args[i]:match("^([^=]+)=(.*)$")
    key = key or args[i]
    if key == "--help" or key == "-h" then
      print("usage: tests/check-all [--rev REVISION] [--proofs] [--report FILE] [-j JOBS]")
      return 0
    elseif key == "--proofs" and not value then
      opts.proofs = true
    elseif key == "--rev" or key == "--report" or key == "-j" or key == "--jobs" then
      if not value then i = i + 1; value = assert(args[i], "missing value for " .. key) end
      if key == "--rev" then opts.rev = value
      elseif key == "--report" then opts.report = value
      else
        local jobs = tonumber(value)
        assert(jobs and jobs % 1 == 0, "jobs must be an integer")
        opts.jobs = math.max(1, jobs)
      end
    else
      error("unknown option: " .. key, 0)
    end
    i = i + 1
  end
  local T = require("tam_test")
  local start, epoch = P.now(), os.time()
  local checkout = T.with_tempdir(function(parent)
    local clone, full = M.clean_clone(repo, opts.rev, parent)
    local env = M.clean_environment(H.ambient_env(), opts.proofs)
    env.PWD = nil
    env.XDG_RUNTIME_DIR, env.TAM_CHECK_ALL = parent .. "/runtime", "1"
    checked({ "mkdir", "-m", "700", env.XDG_RUNTIME_DIR })
    local prefix = M.prepare_libtam(repo, clone, parent, env)
    M.prepare_lua(repo, parent)
    M.prepare_twig(repo, parent)
    if prefix then
      env.LIBTAM_PREFIX = prefix
      env.PKG_CONFIG_PATH = prefix .. "/lib/pkgconfig" .. (env.PKG_CONFIG_PATH and ":" .. env.PKG_CONFIG_PATH or "")
    end
    local lua_bin = env.LUA or (arg and arg[-1]) or "lua5.5"
    env.LUA = lua_bin
    return { full, execute(discover(clone, lua_bin), env, opts.jobs) }
  end)
  local revision, results = checkout[1], checkout[2]
  local ours, elsewhere = core_dumps(epoch)
  local passed = #results > 0 and (ours == H.NULL or #ours == 0)
  for _, result in ipairs(results) do if result.result ~= 0 then passed = false end end
  local report = { revision = revision, proofs = opts.proofs, units = results, seconds = P.now() - start,
    coreDumps = ours, coreDumpsElsewhere = elsewhere, passed = passed }
  summarize(report)
  if opts.report then P.write(opts.report, H.json_encode(report) .. "\n") end
  return passed and 0 or 1
end

return M
