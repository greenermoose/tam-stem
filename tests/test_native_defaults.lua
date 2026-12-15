--- Native system defaults: exact values, vendor-only paths, recorded origins.
local H = require("harness")

local ROOT = H.ROOT
local DESKTOP = ROOT .. "/src/desktop"
local BASE = DESKTOP .. "/native/defaults"
local NATIVE_ROOT = BASE .. "/root"
local INHERITED = { "omarchy", "omacom", "basecamp" }

local T = H.suite("test_native_defaults")

local function entries()
  local r = H.run({ "find", NATIVE_ROOT, "(", "-type", "f", "-o", "-type", "l", ")", "-print" })
  H.eq(r.code, 0, r.err)
  local out = {}
  for _, line in ipairs(H.splitlines(r.out)) do
    out[#out + 1] = line:sub(#NATIVE_ROOT + 2)
  end
  table.sort(out)
  return out
end

local function ini(relative)
  return H.ini_decode(H.read(NATIVE_ROOT .. "/" .. relative))
end

local function assignments(relative)
  local values = {}
  for _, line in ipairs(H.splitlines(H.read(NATIVE_ROOT .. "/" .. relative))) do
    local t = line:match("^%s*(.-)%s*$")
    if t ~= "" and t:sub(1, 1) ~= "#" then
      local k, v = t:match("^([^=]+)=(.*)$")
      H.not_nil(k, "bad assignment line: " .. t)
      k = k:match("^%s*(.-)%s*$")
      v = v:match("^%s*(.-)%s*$")
      values[k] = v
    end
  end
  return values
end

local function pad4(mode)
  return ("0000" .. mode):sub(-4)
end

T("origins record every entry exactly", function()
  local origins = H.json_decode(H.read(BASE .. "/origins.json"))
  H.eq(origins.files and (function()
    local keys = {}
    for k in pairs(origins.files) do keys[#keys + 1] = k end
    table.sort(keys)
    return keys
  end)() or {}, entries())
  for _, relative in ipairs(entries()) do
    local entry = origins.files[relative]
    H.not_nil(entry, relative)
    local path = NATIVE_ROOT .. "/" .. relative
    if entry.link ~= nil then
      H.ok(H.islink(path), relative)
      H.eq(H.readlink(path), entry.link, relative)
      local resolved = H.run({ "readlink", "-f", "--", path })
      H.eq(resolved.code, 0)
      resolved = resolved.out:gsub("%s+$", "")
      H.ok(resolved:sub(1, #NATIVE_ROOT) == NATIVE_ROOT
        and (resolved == NATIVE_ROOT or resolved:sub(#NATIVE_ROOT + 1, #NATIVE_ROOT + 1) == "/"), relative)
      H.ok(H.isfile(resolved), relative)
    else
      H.ok(not H.islink(path), relative)
      H.eq(H.sha256(path), entry.sha256, relative)
      H.eq(pad4(H.stat_mode(path)), entry.mode, relative)
    end
  end
  H.ok(H.isfile(BASE .. "/" .. origins.license), "license")
end)

T("vendor locations and tamlinux names only", function()
  local origins = H.json_decode(H.read(BASE .. "/origins.json")).files
  for _, relative in ipairs(entries()) do
    H.ok(relative:sub(1, 8) == "usr/lib/" or relative:sub(1, 10) == "usr/share/", relative)
    local derived = origins[relative].derivedFrom or ""
    H.ne("/" .. derived:gsub("^/*", ""), "/" .. relative, relative)
    local name = relative:match("([^/]*)$")
    H.ok(name:find("tamlinux", 1, true) or name == "tam-fcitx5.service"
      or name == "tam-bt-agent.service" or name == "tam-hibernate-swap", relative)
    for _, word in ipairs(INHERITED) do
      H.not_contains(relative:lower(), word, relative)
      if not H.islink(NATIVE_ROOT .. "/" .. relative) then
        H.not_contains(H.read(NATIVE_ROOT .. "/" .. relative):lower(), word, relative)
      end
    end
  end
end)

T("memory and swap values", function()
  H.eq(ini("usr/lib/systemd/zram-generator.conf.d/90-tamlinux.conf").zram0,
    { ["zram-size"] = "ram", ["compression-algorithm"] = "zstd", ["swap-priority"] = "100" })
  H.eq(assignments("usr/lib/sysctl.d/70-tamlinux.conf"), {
    ["kernel.sysrq"] = "244", ["net.ipv4.tcp_mtu_probing"] = "1", ["vm.swappiness"] = "150",
    ["vm.vfs_cache_pressure"] = "50", ["vm.page-cluster"] = "0", ["vm.watermark_boost_factor"] = "0",
    ["vm.watermark_scale_factor"] = "125", ["vm.dirty_background_bytes"] = "67108864",
    ["vm.dirty_bytes"] = "268435456", ["vm.dirty_writeback_centisecs"] = "1500",
  })
  local lines = {}
  for _, line in ipairs(H.splitlines(H.read(NATIVE_ROOT .. "/usr/lib/tmpfiles.d/tamlinux-zswap.conf"))) do
    if line ~= "" and line:sub(1, 1) ~= "#" then lines[#lines + 1] = line end
  end
  H.eq(lines, { "w! /sys/module/zswap/parameters/enabled - - - - N" })
  H.eq(ini("usr/lib/systemd/oomd.conf.d/10-tamlinux.conf").OOM,
    { DefaultMemoryPressureDurationSec = "20s", DefaultMemoryPressureLimit = "50%" })
  H.eq(ini("usr/lib/systemd/user/app.slice.d/10-tamlinux-oomd.conf").Slice,
    { ManagedOOMMemoryPressure = "kill", ManagedOOMSwap = "kill" })
  local preset = {}
  for _, line in ipairs(H.splitlines(H.read(NATIVE_ROOT .. "/usr/lib/systemd/system-preset/80-tamlinux.preset"))) do
    if line ~= "" and line:sub(1, 1) ~= "#" then preset[#preset + 1] = line end
  end
  H.eq(preset, { "enable systemd-oomd.service" })
  local modprobe = {}
  for _, line in ipairs(H.splitlines(H.read(NATIVE_ROOT .. "/usr/lib/modprobe.d/50-tamlinux-nouveau.conf"))) do
    if line ~= "" and line:sub(1, 1) ~= "#" then modprobe[#modprobe + 1] = line end
  end
  H.eq(modprobe, { "options nouveau atomic=1" })
end)

T("session manager and service values", function()
  H.eq(ini("usr/lib/systemd/logind.conf.d/10-tamlinux-power-key.conf").Login,
    { HandlePowerKey = "ignore", InhibitDelayMaxSec = "15" })
  for _, manager in ipairs({ "system", "user" }) do
    H.eq(ini("usr/lib/systemd/" .. manager .. ".conf.d/20-tamlinux-nofile.conf").Manager,
      { DefaultLimitNOFILE = "65536:524288" }, manager)
  end
  H.eq(ini("usr/lib/systemd/system.conf.d/10-tamlinux-faster-shutdown.conf").Manager,
    { DefaultTimeoutStopSec = "5s" })
  H.eq(ini("usr/lib/systemd/system/user@.service.d/10-tamlinux-faster-shutdown.conf").Service,
    { TimeoutStopSec = "5s" })
  H.eq(ini("usr/lib/NetworkManager/conf.d/tamlinux-wifi-powersave.conf").connection,
    { ["wifi.powersave"] = "2" })
  H.contains(H.read(NATIVE_ROOT .. "/usr/lib/systemd/system/plocate-updatedb.service.d/10-tamlinux.conf"),
    "ExecStart=\nExecStart=/usr/bin/updatedb --prune-bind-mounts=no --add-prunepaths=/.snapshots\n")
  H.eq(ini("usr/lib/systemd/system/plocate-updatedb.service.d/20-tamlinux-ac-only.conf").Unit,
    { ConditionACPower = "true" })
  H.eq(ini("usr/lib/systemd/system/docker.service.d/10-tamlinux-no-block-boot.conf").Unit,
    { DefaultDependencies = "no" })
end)

T("input method and pairing agent ship enabled", function()
  H.eq(assignments("usr/lib/environment.d/10-tamlinux-fcitx.conf"), {
    INPUT_METHOD = "fcitx", QT_IM_MODULE = "fcitx",
    XMODIFIERS = "@im=fcitx", SDL_IM_MODULE = "fcitx",
  })
  for _, c in ipairs({
    { "tam-fcitx5.service", "/usr/bin/fcitx5" },
    { "tam-bt-agent.service", "/usr/bin/bt-agent" },
  }) do
    local parsed = ini("usr/lib/systemd/user/" .. c[1])
    H.eq(parsed.Unit.ConditionPathExists, c[2], c[1])
    H.ok(parsed.Service.ExecStart:sub(1, #c[2] + 1) == c[2] .. " ", c[1])
    H.eq(parsed.Install.WantedBy, "graphical-session.target", c[1])
    H.eq(H.readlink(NATIVE_ROOT .. "/usr/lib/systemd/user/graphical-session.target.wants/" .. c[1]),
      "../" .. c[1], c[1])
  end
  local agent = ini("usr/lib/systemd/user/tam-bt-agent.service")
  local fcitx = ini("usr/lib/systemd/user/tam-fcitx5.service")
  H.eq(fcitx.Service.Restart, "on-failure")
  H.eq(agent.Service.ExecStart, "/usr/bin/bt-agent -c NoInputNoOutput")
  H.contains(agent.Unit.After, "bt-agent.service")
  H.contains(agent.Service.ExecCondition,
    "! /usr/bin/systemctl --user is-active --quiet bt-agent.service")
end)

T("sleep hook is executable bash", function()
  local hook = NATIVE_ROOT .. "/usr/lib/systemd/system-sleep/tamlinux-unmount-fuse"
  local mode = tonumber(H.stat_mode(hook), 8)
  H.ok(mode % 8 >= 1 or math.floor(mode / 64) % 8 >= 1, hook)
  H.contains(H.read(hook), "[[ -x /usr/lib/systemd/system-sleep/unmount-fuse ]] && exit 0")
  H.ok(H.read(hook):sub(1, 12) == "#!/bin/bash\n", "shebang")
  H.eq(H.run({ "/usr/bin/bash", "-n", hook }).code, 0)
end)

local function fontconf()
  local text = H.read(NATIVE_ROOT .. "/usr/share/fontconfig/conf.avail/50-tamlinux.conf")
  local strong = {}
  for block in text:gmatch("<match(.-)</match>") do
    local test = block:match('<test name="family"(.-)</test>')
    local edit = block:match('<edit(.-)</edit>')
    if test and edit and edit:find('mode="assign"', 1, true) then
      local tname = test:match("<string>(.-)</string>")
      local ename = edit:match("<string>(.-)</string>")
      if tname and ename then strong[tname] = ename end
    end
  end
  local aliases = {}
  for block in text:gmatch("<alias>(.-)</alias>") do
    local key = block:match("<family>(.-)</family>")
    local prefer = block:match("<prefer>%s*<family>(.-)</family>")
    local accept = {}
    local ablock = block:match("<accept>(.-)</accept>")
    if ablock then
      for fam in ablock:gmatch("<family>(.-)</family>") do accept[#accept + 1] = fam end
    end
    if key then aliases[key] = { prefer = prefer, accept = accept } end
  end
  return strong, aliases
end

T("font rules", function()
  local strong, aliases = fontconf()
  H.eq(strong, { ["sans-serif"] = "Liberation Sans", serif = "Liberation Serif",
    monospace = "JetBrains Mono" })
  for _, family in ipairs({ "system-ui", "-apple-system", "BlinkMacSystemFont" }) do
    H.eq(aliases[family].prefer, "Liberation Sans", family)
  end
  local found = false
  for _, f in ipairs(aliases["sans-serif"].accept) do
    if f == "Noto Color Emoji" then found = true end
  end
  H.ok(found)
  -- Nerd Font icons come from the symbols-only font, never from a second
  -- copy of a full text font.
  for _, family in ipairs({ "JetBrains Mono", "Liberation Sans", "sans-serif" }) do
    H.eq(aliases[family].accept[1], "Symbols Nerd Font Mono", family)
  end
  H.ok(not H.read(NATIVE_ROOT .. "/usr/share/fontconfig/conf.avail/50-tamlinux.conf")
    :find("Nerd Font</", 1, true), "no full Nerd Font family is named")
  H.eq(H.readlink(NATIVE_ROOT .. "/usr/share/fontconfig/conf.default/50-tamlinux.conf"),
    "../conf.avail/50-tamlinux.conf")
end)

-- A private fontconfig setup: the system defaults with this checkout's
-- 50-tamlinux.conf in place of any installed copy.
local function fontconfig_env(families)
  local dir = H.tmpdir("tamlinux-fonts")
  local confd = dir .. "/conf.d"
  H.mkdirp(confd)
  for _, name in ipairs(H.listdir("/usr/share/fontconfig/conf.default")) do
    if name ~= "50-tamlinux.conf" then
      H.symlink("/usr/share/fontconfig/conf.default/" .. name, confd .. "/" .. name)
    end
  end
  H.symlink(NATIVE_ROOT .. "/usr/share/fontconfig/conf.avail/50-tamlinux.conf",
    confd .. "/50-tamlinux.conf")
  local fonts = "/usr/share/fonts"
  if families then
    fonts = dir .. "/fonts"
    H.mkdirp(fonts)
    local index = 0
    for _, family in ipairs(families) do
      local listing = H.run({ "fc-list", "-f", "%{file}\n", ":family=" .. family },
        { env = { PATH = "/usr/bin", HOME = dir } })
      H.eq(listing.code, 0, listing.err)
      local paths = H.splitlines(listing.out)
      H.skip_unless(#paths > 0 and paths[1] ~= "", family .. " not installed")
      for _, path in ipairs(paths) do
        index = index + 1
        H.symlink(path, fonts .. "/" .. index .. "-" .. path:match("[^/]+$"))
      end
    end
  end
  local config = dir .. "/fonts.conf"
  H.write(config, '<?xml version="1.0"?><!DOCTYPE fontconfig SYSTEM "fonts.dtd"><fontconfig>'
    .. "<dir>" .. fonts .. "</dir>"
    .. "<cachedir>" .. dir .. "/cache</cachedir>"
    .. "<include>" .. confd .. "</include>"
    .. "</fontconfig>")
  return { FONTCONFIG_FILE = config, PATH = "/usr/bin", HOME = dir }
end

T("font rules resolve with real fontconfig", function()
  H.skip_unless(H.which("fc-match") and H.isdir("/usr/share/fontconfig/conf.default"),
    "fontconfig not installed")
  local env = fontconfig_env()
  local available = H.run({ "fc-list", ":family=Liberation Sans", "family" }, { env = env })
  H.eq(available.code, 0, available.err)
  if available.out:gsub("%s+", "") == "" then H.skip("Liberation Sans not installed") end
  for _, family in ipairs({ "sans-serif", "system-ui", "-apple-system" }) do
    local r = H.run({ "fc-match", "-f", "%{family[0]}", ":family=" .. family }, { env = env })
    H.eq(r.code, 0, r.err)
    H.eq(r.out, "Liberation Sans", family)
  end
end)

T("monospace text and Nerd Font icons resolve with real fontconfig", function()
  H.skip_unless(H.which("fc-match") and H.isdir("/usr/share/fontconfig/conf.default"),
    "fontconfig not installed")
  -- Limit this test to the fonts in the native defaults. A legacy full
  -- Nerd Font can supply the same codepoints while a host is transitioning.
  local env = fontconfig_env({ "JetBrains Mono", "Symbols Nerd Font Mono", "Liberation Sans" })
  local text = H.run({ "fc-match", "-f", "%{family[0]}", "monospace" }, { env = env })
  H.eq(text.code, 0, text.err)
  H.eq(text.out, "JetBrains Mono")
  -- U+F015 (home) and U+F0EC2 (a Material Design icon the dock draws).
  for _, cp in ipairs({ "f015", "f0ec2" }) do
    for _, family in ipairs({ "monospace", "sans-serif" }) do
      local r = H.run({ "fc-match", "-f", "%{family[0]}", family .. ":charset=" .. cp },
        { env = env })
      H.eq(r.code, 0, r.err)
      H.eq(r.out, "Symbols Nerd Font Mono", family .. " " .. cp)
    end
  end
end)
