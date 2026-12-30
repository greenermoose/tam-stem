--- Native stem installation stays under its prefix and is reproducible.
local H = require("harness")

local ROOT = H.ROOT
local CURRENT = "/usr/lib/tamlinux/current"

local T = H.suite("test_product_install")

local function install(prefix, stage, version, name)
  local lua = os.getenv("LUA") or "lua5.5"
  return H.run({ lua, "-E", ROOT .. "/src/desktop/install-stem.lua",
    "--prefix", prefix, "--destdir", stage, "--cultivar-version", version,
    "--cultivar-name", name }, { cwd = "/", timeout = 120,
    env = { LUA = lua } })
end

local function payload_install(tmp)
  local r = install(CURRENT, tmp, "0.7.27", "Northern Torch")
  H.eq(r.code, 0, r.err)
  return tmp .. CURRENT
end

T("standalone stem does not publish a product version", function()
  local tmp = H.tmpdir("stem-component")
  local share = tmp .. CURRENT .. "/share/tamlinux"
  local r = install(CURRENT, tmp, "", "")
  H.eq(r.code, 0, r.err)
  for _, file in ipairs({ "version", "cultivar", "assets/version" }) do
    H.ok(not H.exists(share .. "/" .. file), file)
  end
  payload_install(tmp)
  r = install(CURRENT, tmp, "", "")
  H.eq(r.code, 0, r.err)
  H.eq(H.read(share .. "/version"), "0.7.27\n")
  H.eq(H.read(share .. "/cultivar"), "Northern Torch\n")
end)

T("native payload", function()
  local tmp = H.tmpdir("stem-payload")
  local root = payload_install(tmp)
  H.ok(not H.exists(tmp .. "/etc"))
  H.ok(not H.exists(tmp .. "/home"))
  H.eq(H.run({ "test", "-x", root .. "/bin/tam-desktop" }).code, 0)
  H.ok(H.isfile(root .. "/share/tamlinux/session/console.lua"))
  -- The graphical session, shell host, menus, plugins and session units come
  -- from tam-twig (D303); installing both must never stage the same file.
  for _, path in ipairs({ "bin/tam-menu", "bin/tam-pane-session", "bin/tam-app",
    "bin/tam-protocol-shadow", "share/tamlinux/session/tam-pane-session",
    "share/tamlinux/session/tam-pane.lua", "share/tamlinux/shell",
    "share/tamlinux/plugins", "share/tamlinux/menu", "share/systemd/user",
    "share/xdg-desktop-portal" }) do
    H.ok(not H.exists(root .. "/" .. path), path)
  end
  H.ok(not H.exists(root .. "/share/tamlinux/session/uwsm-env"))
  H.eq(#H.find(root .. "/share/tamlinux", "*.qml"), 0)
  H.ok(H.isfile(root .. "/share/tamlinux/native/defaults/origins.json"))
  H.ok(not H.exists(root .. "/share/tamlinux/native/hyprland-reload-guard"))
  H.ok(not H.exists(root .. "/bin/tam-hyprland-session"))
  H.not_contains(H.read(root .. "/share/tamlinux/capture-tools.json"), "hyprpicker")
  H.eq(H.read(root .. "/share/tamlinux/README"), H.read(ROOT .. "/src/desktop/README"))
  H.eq(#H.find(root .. "/share/tamlinux", "README.md"), 0)
  H.ok(not H.exists(root .. "/share/tamlinux/assets/fonts/source.ttf"))
  for _, font in ipairs({ "TamlinuxIcons.ttf", "NotoEmoji-Regular.ttf" }) do
    H.ok(H.isfile(root .. "/share/fonts/truetype/" .. font), font)
    H.ok(not H.exists(root .. "/share/tamlinux/assets/fonts/" .. font), font)
  end
  H.contains(H.read(root .. "/share/tamlinux/assets/fonts/OFL-NotoEmoji.txt"), "SIL Open Font License")
  H.eq(#H.find(root .. "/share/tamlinux", "*.pyc"), 0)
  H.eq(#H.find(root .. "/share/tamlinux/assets/themes", "vscode.json"), 0)
  H.eq((H.read(root .. "/share/tamlinux/version"):gsub("%s+$", "")), "0.7.27")
  H.eq((H.read(root .. "/share/tamlinux/cultivar"):gsub("%s+$", "")), "Northern Torch")
end)

-- Grow deletes share/tamlinux/native once it has staged the system files.
T("tam-dns finds its helper after Grow stages the product", function()
  local tmp = H.tmpdir("stem-dns")
  local r = H.run({ "make", "-C", ROOT .. "/src/commands/tam-dns", "install",
    "PREFIX=" .. CURRENT, "DESTDIR=" .. tmp }, { timeout = 60 })
  H.eq(r.code, 0, r.err)
  local root = tmp .. CURRENT
  local helper = H.read(root .. "/bin/tam-dns"):match('"%$prefix/(share/[^"]+)"')
  H.not_nil(helper)
  H.ok(H.isfile(root .. "/" .. helper), helper)
  for _, path in ipairs(H.find(ROOT .. "/src/commands", "tam-*")) do
    if H.isfile(path) and H.read(path):sub(1, 2) == "#!" then
      H.not_contains(H.read(path), "share/tamlinux/native", path)
    end
  end
end)

T("reproducible data", function()
  local tmp = H.tmpdir("stem-repro")
  local function contents(sub)
    local stage = tmp .. sub
    payload_install(stage)
    local r = H.run({ "find", stage .. CURRENT, "-type", "f", "-print" },
      { timeout = 60 })
    H.eq(r.code, 0, r.err)
    local out = {}
    for _, p in ipairs(H.splitlines(r.out)) do
      out[p:sub(#(stage .. CURRENT) + 2)] = H.sha256(p)
    end
    return out
  end
  H.eq(contents("/a"), contents("/b"))
end)

T("bad prefix", function()
  for _, prefix in ipairs({ "relative", "/usr/../etc", "/usr/./lib" }) do
    local r = install(prefix, "/unused", "0.7.27", "Northern Torch")
    H.eq(r.code, 1, prefix)
    H.contains(r.err, "PREFIX must be absolute")
  end
end)

T("validate cultivar", function()
  local tmp = H.tmpdir("stem-cultivars")
  for _, c in ipairs({
    { "0.7.27", "Northern Torch" }, { "0.8.0", "Bear Swamp" },
    { "0.9.0", "Newport Beauty" }, { "1.0.0", "Craftsbury Flats" },
    { "0.1.0", "Development" }, { "0.1.0", "" },
  }) do
    local r = install(CURRENT, tmp, c[1], c[2])
    H.eq(r.code, 0, r.err)
    local expected = c[2] == "" and "Development" or c[2]
    H.eq(H.read(tmp .. CURRENT .. "/share/tamlinux/cultivar"), expected .. "\n")
  end
  for _, c in ipairs({
    { "0.6.42", "KBN WB" }, { "0.7.26", "Northern Torch" }, { "0.8.0", "Northern Torch" }, { "1.4.0", "Northern Torch" },
    { "invalid", "Northern Torch" },
  }) do
    local r = install(CURRENT, tmp, c[1], c[2])
    H.eq(r.code, 1, c[1] .. "/" .. c[2])
    H.contains(r.err, "cultivar")
  end
end)
