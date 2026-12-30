#!/usr/bin/env lua5.5
-- Publish absent application/session defaults. Existing files and links win.

do
  local src = debug.getinfo(1, "S").source:match("^@(.*)$") or ""
  local dir = src:match("^(.*)/[^/]+$") or "."
  local home = os.getenv("HOME") or ""
  package.cpath = (src:find("/src/desktop/", 1, true) and (dir .. "/../../../../tam-moon/build/lua55/?.so;") or "")
    .. (home ~= "" and (home .. "/.local/lib/lua/5.5/?.so;") or "")
    .. "/usr/lib/lua/5.5/?.so"
end

local ffi = require("ffi")

do
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  if src then
    ffi.cdef[[ char *realpath(const char *path, char *resolved_path); void free(void *ptr); ]]
    local r = ffi.C.realpath(src, nil)
    local resolved = r ~= nil and ffi.string(r) or src
    if r ~= nil then ffi.C.free(r) end
    local dir = resolved:match("^(.*)/[^/]+$") or "."
    if dir:sub(-16) == "/desktop/session" then
      package.path = dir .. "/../../../../libtam/lua/?.lua;/usr/share/tamlinux/lua/?.lua"
    else
      package.path = dir .. "/../lua/?.lua;/usr/share/tamlinux/lua/?.lua"
    end
  end
end

local json = require("tam.json")
local posix = require("tam.posix")

ffi.cdef[[
int linkat(int olddirfd, const char *oldpath, int newdirfd, const char *newpath, int flags);
]]

local C = ffi.C
local M = {}

local function has_symlink_parent(path)
  local cur = posix.dirname(path)
  while true do
    if posix.is_link(cur) then return true end
    local parent = posix.dirname(cur)
    if parent == cur then break end
    cur = parent
  end
  return false
end

function M.initialize(assets, environ)
  environ = environ or posix.environ()
  local home = environ.HOME
  if not home or home == "" then error("HOME is required", 0) end
  local config = (environ.XDG_CONFIG_HOME and environ.XDG_CONFIG_HOME ~= "") and environ.XDG_CONFIG_HOME or (home .. "/.config")
  local state = (environ.XDG_STATE_HOME and environ.XDG_STATE_HOME ~= "") and environ.XDG_STATE_HOME or (home .. "/.local/state")
  for _, p in ipairs({ home, config, state }) do
    if p:sub(1, 1) ~= "/" then error("Home and XDG paths must be absolute", 0) end
  end

  local current = state .. "/tamlinux/current/theme"
  local entries = {}
  local function add(target, data)
    entries[#entries + 1] = { target = target, data = data }
  end

  for _, pair in ipairs({
    { "alacritty/alacritty.toml", "alacritty.toml" },
    { "kitty/kitty.conf", "kitty.conf" },
    { "ghostty/config", "ghostty.conf" },
    { "fontconfig/conf.d/99-tamlinux-monospace.conf", "fonts.conf" },
  }) do
    local raw = assert(posix.read_file(assets .. "/defaults/" .. pair[2]))
    local text = (raw:gsub("~/.local/state/tamlinux/current/theme", function() return current end))
    add(config .. "/" .. pair[1], text)
  end

  add(config .. "/micro/bindings.json", assert(posix.read_file(assets .. "/defaults/micro-bindings.json")))

  local micro_scheme = config .. "/micro/colorschemes/tamlinux.micro"
  if not posix.exists(micro_scheme) and not posix.is_link(micro_scheme) then
    add(micro_scheme, false)
    add(config .. "/micro/settings.json", '{"colorscheme": "tamlinux"}\n')
  end

  local personal_imv = { home .. "/.config/imv/config", home .. "/.imv_config", home .. "/.imv/config" }
  local has_imv = (environ.imv_config ~= nil and environ.imv_config ~= "")
  for _, p in ipairs(personal_imv) do
    if posix.exists(p) or posix.is_link(p) then has_imv = true; break end
  end
  if not has_imv then
    add(config .. "/imv/config", assert(posix.read_file(assets .. "/defaults/imv.conf")))
  end

  add(config .. "/helix/config.toml", 'theme = "tamlinux"\n')
  add(config .. "/helix/themes/tamlinux.toml", false)
  add(config .. "/xdg-terminals.list",
    "tamlinux-tam-last.desktop\nAlacritty.desktop\nfoot.desktop\nkitty.desktop\ncom.mitchellh.ghostty.desktop\n")

  local mime = {
    "[Default Applications]",
    "inode/directory=org.gnome.Nautilus.desktop",
    "application/pdf=org.gnome.Evince.desktop",
    "x-scheme-handler/http=chromium.desktop",
    "x-scheme-handler/https=chromium.desktop",
    "text/plain=Helix.desktop",
  }
  for _, kind in ipairs({ "image/png", "image/jpeg", "image/gif", "image/webp", "image/bmp", "image/tiff" }) do
    mime[#mime + 1] = kind .. "=imv.desktop"
  end
  for _, kind in ipairs({ "video/mp4", "video/x-msvideo", "video/x-matroska", "video/webm", "video/mpeg", "video/ogg", "application/ogg" }) do
    mime[#mime + 1] = kind .. "=mpv.desktop"
  end
  add(config .. "/mimeapps.list", table.concat(mime, "\n") .. "\n")
  add(state .. "/tamlinux/defaults/editor", "helix\n")

  local written = json.array()
  for _, item in ipairs(entries) do
    local target, data = item.target, item.data
    if not posix.exists(target) and not posix.is_link(target) then
      if has_symlink_parent(target) then
        error("Symlink parent at default destination", 0)
      end
      local parent = posix.dirname(target)
      assert(posix.makedirs(parent, tonumber("700", 8)))
      local tmpl = parent .. "/.tamlinux-default-XXXXXX"
      local buf = ffi.new("char[?]", #tmpl + 1)
      ffi.copy(buf, tmpl)
      local fd = C.mkstemp(buf)
      if fd < 0 then error("mkstemp failed: " .. posix.strerror(), 0) end
      local tmp = ffi.string(buf)
      local ok, err = pcall(function()
        if data == false then
          C.close(fd); fd = -1
          C.unlink(tmp)
          local leaf = (target == micro_scheme) and "micro.micro" or "helix.toml"
          assert(posix.symlink(current .. "/" .. leaf, tmp))
        else
          local ptr = ffi.cast("const char *", data)
          local rem, off = #data, 0
          while rem > 0 do
            local n = tonumber(C.write(fd, ptr + off, rem))
            if n < 0 then
              if ffi.errno() ~= posix.EINTR then error("write failed: " .. posix.strerror(), 0) end
            else
              off = off + n; rem = rem - n
            end
          end
          C.fsync(fd)
          C.close(fd); fd = -1
        end
        if C.linkat(posix.AT_FDCWD, tmp, posix.AT_FDCWD, target, 0) == 0 then
          written[#written + 1] = target
        elseif ffi.errno() ~= posix.EEXIST then
          error("linkat failed: " .. posix.strerror(), 0)
        end
      end)
      if fd >= 0 then C.close(fd) end
      C.unlink(tmp)
      if not ok then error(err, 0) end
    end
  end
  return written
end

if not pcall(debug.getlocal, 4, 1) then
  local ok, res = pcall(function()
    if #arg < 1 then error("assets directory required", 0) end
    return M.initialize(arg[1], posix.environ())
  end)
  if not ok then
    io.stderr:write("tam-session-init: " .. tostring(res) .. "\n")
    os.exit(1)
  end
  print(json.encode({ created = res }))
end

return M
