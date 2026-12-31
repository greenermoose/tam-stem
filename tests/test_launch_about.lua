-- Tests for tam-launch-about cultivar, scion, rootstock, and asset resolution.
local H = require("harness")
local T = H.suite("test_launch_about")

local SCRIPT = H.ROOT .. "/src/commands/tam-launch-about/tam-launch-about"
local ASSETS = H.ROOT .. "/src/desktop/assets"

local function run_about(env)
  local merged = {
    HOME = env.HOME or "/tmp",
    PATH = env.PATH or os.getenv("PATH"),
    XDG_CONFIG_HOME = env.XDG_CONFIG_HOME or "/tmp/tam-about-no-xdg",
    TAMLINUX_ASSETS_DIR = env.TAMLINUX_ASSETS_DIR,
    TAMLINUX_ROOT = env.TAMLINUX_ROOT,
    TAMLINUX_OS_RELEASE = env.TAMLINUX_OS_RELEASE,
    TAMLINUX_ACTIVE_JSON = env.TAMLINUX_ACTIVE_JSON,
    TAMLINUX_INIT_OVERRIDE = env.TAMLINUX_INIT_OVERRIDE,
    TAMLINUX_PKG_MANAGER_OVERRIDE = env.TAMLINUX_PKG_MANAGER_OVERRIDE,
    TAMLINUX_CULTIVAR = env.TAMLINUX_CULTIVAR,
    TAMLINUX_VERSION = env.TAMLINUX_VERSION,
  }
  return H.run({ env.BIN or SCRIPT, "--print" }, { env = merged, timeout = 15 })
end

T("renders cultivar, version, scion digest, and rootstock for each rootstock family", function()
  local cases = {
    {
      name = "arch",
      os_release = 'NAME="Arch Linux"\nPRETTY_NAME="Arch Linux"\nID=arch\n',
      init = "systemd",
      pkg = "pacman",
      version = "0.9.2",
      cultivar = "Newport Beauty",
      digest = "22d9f5ab64e2c1e59aadd91569dae1139abb6eb80b8e6cf54df863550684d29f",
      want_cultivar = "Newport Beauty 0.9.2 (22d9f5ab64e2)",
      want_rootstock = "Arch Linux (systemd · pacman)",
    },
    {
      name = "void",
      os_release = 'NAME="Void"\nPRETTY_NAME="Void Linux"\nID=void\n',
      init = "runit",
      pkg = "xbps",
      version = "0.8.11",
      cultivar = "Bear Swamp",
      digest = "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
      want_cultivar = "Bear Swamp 0.8.11 (abcdef012345)",
      want_rootstock = "Void Linux (runit · xbps)",
    },
    {
      name = "alpine",
      os_release = 'NAME="Alpine Linux"\nPRETTY_NAME="Alpine Linux v3.21"\nID=alpine\n',
      init = "OpenRC",
      pkg = "apk",
      version = "0.9.2",
      cultivar = "Newport Beauty",
      digest = "",
      want_cultivar = "Newport Beauty 0.9.2",
      want_rootstock = "Alpine Linux v3.21 (OpenRC · apk)",
    },
    {
      name = "gentoo",
      os_release = 'NAME="Gentoo"\nPRETTY_NAME="Gentoo Linux"\nID=gentoo\n',
      init = "OpenRC",
      pkg = "portage",
      version = "0.9.2",
      cultivar = "Newport Beauty",
      digest = "",
      want_cultivar = "Newport Beauty 0.9.2",
      want_rootstock = "Gentoo Linux (OpenRC · portage)",
    },
  }

  for _, c in ipairs(cases) do
    local tmp = H.tmpdir("about-" .. c.name)
    local tam_root = tmp .. "/root"
    H.run({ "mkdir", "-p", tam_root .. "/share/tamlinux" })
    H.write(tam_root .. "/VERSION", c.version .. "\n")
    H.write(tam_root .. "/share/tamlinux/cultivar", c.cultivar .. "\n")
    local os_rel = tmp .. "/os-release"
    H.write(os_rel, c.os_release)
    local active = tmp .. "/active.json"
    if c.digest ~= "" then
      H.write(active, ('{"anchor": null, "current": "%s"}\n'):format(c.digest))
    end

    local r = run_about({
      HOME = tmp,
      XDG_CONFIG_HOME = tmp .. "/xdg",
      TAMLINUX_ASSETS_DIR = ASSETS,
      TAMLINUX_ROOT = tam_root,
      TAMLINUX_OS_RELEASE = os_rel,
      TAMLINUX_ACTIVE_JSON = active,
      TAMLINUX_INIT_OVERRIDE = c.init,
      TAMLINUX_PKG_MANAGER_OVERRIDE = c.pkg,
    })
    H.eq(r.code, 0, c.name .. " exit code: " .. r.err)
    H.contains(r.out, c.want_cultivar)
    H.contains(r.out, c.want_rootstock)
  end
end)

T("resolves assets when copied outside the install tree (like /usr/bin/tamlinux)", function()
  local tmp = H.tmpdir("about-copied")
  local copied = tmp .. "/tam-launch-about"
  H.write(copied, H.read(SCRIPT))
  H.run({ "chmod", "755", copied })

  local r = run_about({
    BIN = copied,
    HOME = tmp,
    XDG_CONFIG_HOME = tmp .. "/xdg",
  })
  H.eq(r.code, 0, "copied binary failed: " .. r.err)
  H.contains(r.out, "Hardware")
  H.contains(r.out, "Software")
end)

T("without fastfetch the native fallback still shows the full About set", function()
  -- fastfetch is in no rootstock seed, so a PATH without it is the normal
  -- Alpine/Void/Gentoo case. Symlink just the tools the fallback needs.
  local tmp = H.tmpdir("about-fallback")
  local fakebin = tmp .. "/bin"
  H.run({ "mkdir", "-p", fakebin })
  local tools = { "sh", "env", "head", "sed", "awk", "grep", "stat", "date",
    "df", "uname", "dirname", "readlink", "cat", "ls", "od", "wc", "sort",
    "cut", "tr" }
  local link = "for t in " .. table.concat(tools, " ") ..
    "; do p=$(command -v $t); [ -n \"$p\" ] && ln -sf \"$p\" " .. fakebin .. "/$t; done"
  local lr = H.run({ "sh", "-c", link })
  H.eq(lr.code, 0, "linking fallback tools failed: " .. lr.err)
  H.write(fakebin .. "/tam-theme-current", "#!/bin/bash\necho Gruvbox\n")
  H.run({ "chmod", "755", fakebin .. "/tam-theme-current" })

  local os_rel = tmp .. "/os-release"
  H.write(os_rel, 'NAME="Alpine Linux"\nPRETTY_NAME="Alpine Linux v3.25"\nID=alpine\n')
  local r = run_about({
    HOME = tmp,
    PATH = fakebin,
    XDG_CONFIG_HOME = tmp .. "/xdg",
    TAMLINUX_OS_RELEASE = os_rel,
    TAMLINUX_INIT_OVERRIDE = "OpenRC",
    TAMLINUX_PKG_MANAGER_OVERRIDE = "apk",
    TAMLINUX_CULTIVAR = "Newport Beauty",
    TAMLINUX_VERSION = "0.9.6",
  })
  H.eq(r.code, 0, "fallback exit code: " .. r.err)
  H.contains(r.out, "Hardware")
  H.contains(r.out, "CPU:")
  H.contains(r.out, "Memory:")
  H.contains(r.out, "Swap:")
  H.contains(r.out, "Software")
  H.contains(r.out, "Newport Beauty 0.9.6")
  H.contains(r.out, "Alpine Linux v3.25 (OpenRC · apk)")
  H.contains(r.out, "Kernel:")
  H.contains(r.out, "Theme: Gruvbox")
  H.contains(r.out, "Age / Uptime / Update")
  H.contains(r.out, "Uptime:")
end)
