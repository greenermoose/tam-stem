-- Execute the real read-only update preflight against recovery/transaction data.
local HOME = os.getenv("HOME") or ""
package.path = "../../../tests/lua/?.lua;../../../../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local json = require("tam.json")
local posix = require("tam.posix")
local suite = T.suite("tam-update")

local COMMANDS = posix.realpath("..")
local LUA_ROOT = posix.realpath("../../../../libtam/lua")
  or (HOME ~= "" and posix.realpath(HOME .. "/.local/share/tamlinux/lua"))
  or posix.realpath("/usr/share/tamlinux/lua")
local LUAJIT = os.getenv("LUAJIT") or "luajit"

local function with_preflight(fn)
  T.with_tempdir(function(root)
    local artifact = root .. "/recovery"
    H.write(artifact, "actual prepared recovery bytes")
    local record = root .. "/ready.json"
    local value = {
      schema = 1,
      ready = true,
      operation = "native-update",
      recoveryArtifacts = { { path = artifact, sha256 = H.sha256(artifact) } },
      approvedProviderVersions = { hyprland = "0.56.3-1" },
    }
    local function validate(updates, firmware)
      local name = firmware and "tam-update-firmware" or "tam-update"
      local script = H.read(COMMANDS .. "/" .. name .. "/" .. name)
      local code = assert(script:match("<<'LUA'\n(.-)\nLUA"))
      H.write(record, json.encode(value))
      return P.run({ LUAJIT, "-E", "-", LUA_ROOT, record, updates or "" }, { stdin = code, timeout = 3 })
    end
    fn({ root = root, artifact = artifact, record = record, value = value, validate = validate })
  end)
end

suite.test("approved provider transaction requires matching recovery bytes", function()
  with_preflight(function(f)
    T.eq(f.validate("hyprland 0.56.2-4.1 -> 0.56.3-1").code, 0)
    H.write(f.artifact, "later changed backup")
    T.ok(f.validate("hyprland 0.56.2-4.1 -> 0.56.3-1").code ~= 0)
  end)
end)

suite.test("unreviewed carried provider update is refused", function()
  with_preflight(function(f)
    local r = f.validate("aquamarine 0.15.1-1.1 -> 0.16.0-1")
    T.ok(r.code ~= 0)
    T.contains(r.stderr, "Stage the maintained aquamarine")
  end)
end)

suite.test("malformed update preview is refused", function()
  with_preflight(function(f)
    T.ok(f.validate("unexpected update format").code ~= 0)
  end)
end)

suite.test("wrong operation or absent recovery never authorizes", function()
  with_preflight(function(f)
    for _, change in ipairs({
      { operation = "other" },
      { ready = false },
      { recoveryArtifacts = json.array() },
    }) do
      local saved = {}
      for k, v in pairs(change) do saved[k] = f.value[k]; f.value[k] = v end
      T.ok(f.validate().code ~= 0)
      for k, v in pairs(saved) do f.value[k] = v end
    end
  end)
end)

suite.test("linked recovery artifact requires explicit review", function()
  with_preflight(function(f)
    H.unlink(f.artifact)
    H.symlink("unavailable-backup", f.artifact)
    T.ok(f.validate().code ~= 0)
  end)
end)

suite.test("firmware recovery is separate and rehashed", function()
  with_preflight(function(f)
    T.ok(f.validate("", true).code ~= 0)
    f.value.operation = "firmware-update"
    T.eq(f.validate("", true).code, 0)
    H.write(f.artifact, "changed firmware recovery")
    T.ok(f.validate("", true).code ~= 0)
  end)
end)

local function update_script()
  return H.read(COMMANDS .. "/tam-update/tam-update")
end

suite.test("refuses unattended yay aur upgrades", function()
  local lines = {}
  for _, line in ipairs(H.splitlines(update_script())) do
    lines[#lines + 1] = line:match("^([^#]*)")
  end
  local code = table.concat(lines, "\n")
  local invocations = {}
  for flag in code:gmatch("%f[%w_]yay%s+(%-%S+)") do invocations[#invocations + 1] = flag end
  T.eq(invocations, { "-Qua" })
  T.ok(not code:find("yay%s+%-S"))
end)

suite.test("lists pending aur with qua only", function()
  local text = update_script()
  T.contains(text, "yay -Qua")
  T.contains(text, "list_aur_updates")
  T.contains(text, "review frozen recipes")
end)

suite.test("omarchy repo guard matches only repo column", function()
  local text = update_script()
  T.contains(text, "grep -qi '^omarchy '")
  T.not_contains(text, "grep -qi 'omarchy'")
end)

local function sh_quote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

local function run_check(foreign_out, yay_out, checkupdates_out)
  local res
  T.with_tempdir(function(root)
    local bindir = root .. "/bin"
    H.mkdirp(bindir)
    local pacman = bindir .. "/pacman"
    H.write(pacman, "#!/bin/bash\n"
      .. 'if [[ "${1:-}" == "-Sl" ]]; then printf "core linux 7.3.5-1\\n"; exit 0; fi\n'
      .. 'if [[ "${1:-}" == "-Qm" ]]; then printf "%s" ' .. sh_quote(foreign_out)
      .. '; [[ -n ' .. sh_quote(foreign_out) .. ' ]]; exit $?; fi\nexit 0\n')
    H.chmod("755", pacman)

    local checkupdates = bindir .. "/checkupdates"
    local cu = checkupdates_out or ""
    H.write(checkupdates, "#!/bin/bash\n"
      .. 'if [[ -n ' .. sh_quote(cu) .. ' ]]; then printf "%s" ' .. sh_quote(cu) .. '; exit 0; fi\nexit 2\n')
    H.chmod("755", checkupdates)

    if yay_out ~= nil then
      local yay = bindir .. "/yay"
      H.write(yay, "#!/bin/bash\n"
        .. 'if [[ "${1:-}" != "-Qua" ]]; then echo "forbidden yay flag: $*" >&2; exit 99; fi\n'
        .. 'printf "%s" ' .. sh_quote(yay_out) .. '; [[ -n ' .. sh_quote(yay_out) .. ' ]]; exit $?\n')
      H.chmod("755", yay)
    end
    for _, tool in ipairs({ "grep", "printf" }) do
      local target = "/usr/bin/" .. tool
      if H.exists(target) then H.symlink(target, bindir .. "/" .. tool) end
    end
    local rewritten = update_script():gsub("/usr/bin/pacman", function() return pacman end)
      :gsub("/usr/bin/checkupdates", function() return checkupdates end)
    local runner = root .. "/tam-update"
    H.write(runner, rewritten)
    H.chmod("755", runner)
    res = P.run({ "/usr/bin/bash", runner, "--check" }, { env = { PATH = bindir }, clear_env = true, timeout = 5 })
  end)
  return res
end

suite.test("check lists pending aur and frozen recipe instructions", function()
  local res = run_check(
    "hyprland-plugin-hyprbars 0.56.2-3.1\nvisual-studio-code-bin 1.147.0-1\n",
    "visual-studio-code-bin 1.147.0-1 -> 1.148.0-1\n"
  )
  T.eq(res.code, 0, res.stderr)
  T.contains(res.stdout, "visual-studio-code-bin 1.147.0-1 -> 1.148.0-1")
  T.contains(res.stderr, "Installed foreign/local packages (pacman -Qm):")
  T.contains(res.stderr, "hyprland-plugin-hyprbars 0.56.2-3.1")
  T.contains(res.stderr, "Review frozen recipes in ~/pkgs")
  T.contains(res.stderr, "never run unattended AUR upgrades")
end)

suite.test("check without yay lists foreign packages and frozen instructions", function()
  local res = run_check("hyprland-plugin-hyprbars 0.57.2-1.1\n", nil)
  T.eq(res.code, 0, res.stderr)
  T.contains(res.stderr, "hyprland-plugin-hyprbars 0.57.2-1.1")
  T.contains(res.stderr, "Review frozen recipes in ~/pkgs")
end)

suite.test("check reports explicit none when no foreign packages installed", function()
  local res = run_check("", "")
  T.eq(res.code, 0, res.stderr)
  T.contains(res.stderr, "No foreign or AUR packages installed.")
end)

return suite
