#!/usr/bin/env luajit
-- Observe the running desktop without changing units, settings or applications.
--
-- The report distinguishes mapped files from configured resources and Fontconfig
-- resolution. It remains partial evidence until bound to a complete gate tuple.

local bit = require("bit")
local ffi = require("ffi")

local SELF_PATH
do
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  ffi.cdef[[ char *realpath(const char *path, char *resolved_path); void free(void *ptr); ]]
  local r = src and ffi.C.realpath(src, nil) or nil
  SELF_PATH = r ~= nil and ffi.string(r) or (src or "")
  if r ~= nil then ffi.C.free(r) end
  local dir = SELF_PATH:match("^(.*)/[^/]+$") or "."
  local home = os.getenv("HOME") or ""
  package.path = dir .. "/../../libtam/lua/?.lua;"
    .. (home ~= "" and (home .. "/.local/share/tamlinux/lua/?.lua;") or "")
    .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
end

local json = require("tam.json")
local P = require("tam.posix")
local sha256 = require("tam.sha256")

ffi.cdef[[
  unsigned int getuid(void);
  int open(const char *pathname, int flags, ...);
  int close(int fd);
  int fchmod(int fd, unsigned int mode);
  long write(int fd, const void *buf, unsigned long count);
]]

local ENV_KEYS = {}
for _, k in ipairs({
  "HOME", "PATH", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME",
  "XDG_RUNTIME_DIR", "WAYLAND_DISPLAY", "DISPLAY", "XDG_CURRENT_DESKTOP",
  "XDG_SESSION_TYPE", "HYPRLAND_INSTANCE_SIGNATURE", "QML_IMPORT_PATH",
  "QML2_IMPORT_PATH", "QT_QUICK_BACKEND", "QT_QPA_PLATFORM", "QSG_RHI_BACKEND", "QSG_INFO",
  "__EGL_VENDOR_LIBRARY_FILENAMES", "LIBGL_DRIVERS_PATH", "TAMLINUX_GRAPHICS_PROVIDER_ENV",
  "TAMLINUX_QUICKSHELL", "TAMLINUX_QUICKSHELL_IPC", "TAMLINUX_SHELL_DIR",
  "TAMLINUX_PLUGINS_DIR", "TAMLINUX_BAR_LAYOUT", "TAMLINUX_STAY_AWAKE_FILE",
  "TAMLINUX_MENU_EXTENSION", "TAMLINUX_MENU_DEFAULT", "TAMLINUX_BIN",
  "EDITOR", "TERMINAL", "BROWSER", "LIBGL_ALWAYS_SOFTWARE", "GSK_RENDERER",
}) do ENV_KEYS[k] = true end

local UNITS = {
  "tamlinux-shell.service",
  "tam-crash-watch.service",
  "xdg-desktop-portal.service",
  "xdg-desktop-portal-hyprland.service",
  "xdg-desktop-portal-gtk.service",
}
local PROPERTIES_LIST = {
  "LoadState", "ActiveState", "SubState", "MainPID", "FragmentPath",
  "ExecStart", "EnvironmentFiles", "ControlGroup",
}
local PROPERTIES = {}
for _, k in ipairs(PROPERTIES_LIST) do PROPERTIES[k] = true end

local BUS_NAMES = {
  "org.freedesktop.Notifications",
  "org.freedesktop.portal.Desktop",
  "org.freedesktop.impl.portal.desktop.hyprland",
  "org.freedesktop.impl.portal.desktop.gtk",
  "org.freedesktop.secrets",
}

local M = {}

local function resolve_path(p)
  local r = ffi.C.realpath(p, nil)
  if r ~= nil then
    local s = ffi.string(r)
    ffi.C.free(r)
    return s
  end
  return p
end

function M.sha(path)
  return sha256.hex(assert(P.read_file(path)))
end

function M.command(args, env)
  local r = P.run(args, { env = env, timeout = 20 })
  return {
    argv = json.array(args),
    exit = r and r.code or 127,
    stdout = r and r.stdout or "",
    stderr = (r and r.stderr or ""):sub(1, 2000),
  }
end

function M.properties(text)
  local result = {}
  for line in (text .. "\n"):gmatch("(.-)\n") do
    local eq = line:find("=", 1, true)
    if eq then
      local key = line:sub(1, eq - 1)
      if PROPERTIES[key] then
        result[key] = line:sub(eq + 1)
      end
    end
  end
  return result
end

function M.wm_units(text)
  local seen = {}
  local out = json.array({})
  for line in (text .. "\n"):gmatch("(.-)\n") do
    local first = line:match("^%s*(%S+)")
    if first and first:match("^wayland%-wm@[A-Za-z0-9_.:@\\%-]+%.service$") and not seen[first] then
      seen[first] = true
      out[#out + 1] = first
    end
  end
  table.sort(out)
  return out
end

function M.file_identity(path)
  local present = P.exists(path)
  local is_link = P.is_link(path)
  local row = { path = path, present = present, symlink = is_link }
  if is_link then
    row.link = P.readlink(path)
  end
  if present then
    row.resolved = resolve_path(path)
    if P.is_file(path) then
      row.sha256 = M.sha(path)
    end
  end
  return row
end

function M.bus_owner(name)
  local owner = M.command({
    "busctl", "--user", "call", "org.freedesktop.DBus",
    "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetNameOwner", "s", name,
  })
  local row = { exit = owner.exit, name = name }
  local unique = owner.stdout:match('^s "(:[0-9]+%.[0-9]+)"%s*$')
  if not unique then return row end
  local pid_res = M.command({
    "busctl", "--user", "call", "org.freedesktop.DBus",
    "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetConnectionUnixProcessID", "s", unique,
  })
  row.uniqueName = unique
  row.pidExit = pid_res.exit
  local pid_s = pid_res.stdout:match("^u ([0-9]+)%s*$")
  if pid_res.exit == 0 and pid_s then
    row.pid = tonumber(pid_s)
    row.executable = M.file_identity("/proc/" .. pid_s .. "/exe")
  end
  return row
end

function M.environment(data)
  local result = {}
  local inherited = json.array({})
  local pos = 1
  local len = #data
  while pos <= len do
    local nul = data:find("\0", pos, true)
    local field = nul and data:sub(pos, nul - 1) or data:sub(pos)
    local eq = field:find("=", 1, true)
    if eq then
      local name = field:sub(1, eq - 1)
      local val = field:sub(eq + 1)
      if name:sub(1, 8) == "OMARCHY_" then
        inherited[#inherited + 1] = name
      end
      if ENV_KEYS[name] then
        result[name] = val
      end
    end
    if not nul then break end
    pos = nul + 1
  end
  table.sort(inherited)
  return result, inherited
end

function M.mapped_paths(text)
  local seen = {}
  local out = json.array({})
  for line in (text .. "\n"):gmatch("(.-)\n") do
    -- 5 whitespace-separated fields, then rest of line
    local path = line:match("^%s*%S+%s+%S+%s+%S+%s+%S+%s+%S+%s+(.+)$")
    if path and path:sub(1, 1) == "/" and not seen[path] then
      seen[path] = true
      out[#out + 1] = path
    end
  end
  table.sort(out)
  return out
end

function M.process(pid, proc)
  proc = proc or "/proc"
  local base = proc .. "/" .. tostring(pid)
  local info = P.stat(base)
  if not info or info.uid ~= tonumber(ffi.C.getuid()) then
    error("Selected desktop process belongs to a different user")
  end
  local env, inherited = M.environment(assert(P.read_file(base .. "/environ")))
  local maps = M.mapped_paths(assert(P.read_file(base .. "/maps")))
  local files = json.array({})
  for _, name in ipairs(maps) do
    local deleted = name:sub(-10) == " (deleted)"
    local row = { path = name, deleted = deleted }
    if not deleted then
      for k, v in pairs(M.file_identity(name)) do row[k] = v end
    end
    files[#files + 1] = row
  end
  return {
    pid = pid,
    uid = info.uid,
    executable = M.file_identity(base .. "/exe"),
    environment = env,
    inheritedVariableNames = inherited,
    mappedFiles = files,
  }
end

local function which_in_path(name, path_str)
  for dir in (path_str or ""):gmatch("[^:]+") do
    local cand = dir .. "/" .. name
    local st = P.stat(cand)
    if st and st.is_file and bit.band(st.mode, tonumber("111", 8)) ~= 0 then
      return cand
    end
  end
  return nil
end

function M.resolve_commands(names, path_str, selected)
  local result = json.array({})
  for _, name in ipairs(names) do
    local actual = which_in_path(name, path_str)
    local expected = resolve_path(selected .. "/bin/" .. name)
    local actual_res = actual and resolve_path(actual) or nil
    result[#result + 1] = {
      name = name,
      path = actual or json.null,
      resolved = actual_res or json.null,
      expected = expected,
      matchesSelected = (actual_res ~= nil and actual_res == expected),
    }
  end
  return result
end

function M.module_root_matches(value, expected)
  local exp = resolve_path(expected)
  for entry in (value or ""):gmatch("[^:]+") do
    if entry:sub(1, 1) == "/" and resolve_path(entry) == exp then
      return true
    end
  end
  return false
end

function M.plugin_payload(selected, installed)
  local records = json.array({})
  local chosen = {}
  local sel_entries = P.listdir(selected) or {}
  table.sort(sel_entries)
  for _, name in ipairs(sel_entries) do
    if name:sub(1, 5) == "fred." and P.is_file(selected .. "/" .. name .. "/manifest.json") then
      local expected_file = selected .. "/" .. name .. "/manifest.json"
      local actual = installed .. "/" .. name .. "/manifest.json"
      local row = M.file_identity(actual)
      row.id = name
      row.matchesSelected = P.is_file(actual) and M.sha(actual) == M.sha(expected_file)
      records[#records + 1] = row
      chosen[name] = true
    end
  end
  local extra = json.array({})
  for _, name in ipairs(P.listdir(installed) or {}) do
    if name:sub(1, 5) == "fred." and not chosen[name] and P.is_file(installed .. "/" .. name .. "/manifest.json") then
      extra[#extra + 1] = name
    end
  end
  table.sort(extra)
  return records, extra
end

function M.graphics_evidence(pid, env, log, layers, outputs, mode, renderer_tokens, require_notifications)
  renderer_tokens = renderer_tokens or {}
  local renderers = json.array({})
  for r in log:gmatch("OpenGL VENDOR:.-RENDERER:%s*(.-)%s+VERSION:") do
    renderers[#renderers + 1] = r
  end
  local overrides = {}
  local has_override = false
  for _, key in ipairs({ "QT_QUICK_BACKEND", "LIBGL_ALWAYS_SOFTWARE", "QSG_RHI_BACKEND" }) do
    if env[key] ~= nil then
      overrides[key] = env[key]
      has_override = true
    end
  end
  local software = false
  local joined_lower = table.concat(renderers, " "):lower()
  for _, tok in ipairs({ "llvmpipe", "softpipe", "swrast", "swiftshader", "software rasterizer" }) do
    if joined_lower:find(tok, 1, true) then software = true; break end
  end
  local log_lo = log:lower()
  local errors = log_lo:find("egl not available", 1, true) ~= nil
    or log_lo:find("failed to initialize graphics backend", 1, true) ~= nil
    or log_lo:find("failed to create.*opengl") ~= nil

  local surfaces = {}
  local all_surfaces = #outputs > 0
  for _, output in ipairs(outputs) do
    local has_bar, has_bg, has_notif = false, false, false
    local out_tbl = layers[output]
    if type(out_tbl) == "table" and type(out_tbl.levels) == "table" then
      for _, level in pairs(out_tbl.levels) do
        if type(level) == "table" then
          for _, row in ipairs(level) do
            if row.pid == pid and (row.w or 0) > 0 and (row.h or 0) > 0 then
              local ns = row.namespace or ""
              if ns:sub(1, 13) == "tamlinux-bar-" then has_bar = true end
              if ns == "tamlinux-background" then has_bg = true end
              if ns == "tamlinux-notifications" then has_notif = true end
            end
          end
        end
      end
    end
    surfaces[output] = { bar = has_bar, background = has_bg, notifications = has_notif }
    if not (has_bar and has_bg and (has_notif or not require_notifications)) then
      all_surfaces = false
    end
  end

  local renderer_matches = #renderers > 0
  for _, tok in ipairs(renderer_tokens) do
    if not joined_lower:find(tok:lower(), 1, true) then renderer_matches = false end
  end

  local renderer_class_accepted = true
  if mode == "hardware" then
    renderer_class_accepted = (#renderers > 0 and not software)
  end

  local checks = {
    noSoftwareOverrides = not has_override,
    openGLContextObserved = #renderers > 0,
    noContextErrors = not errors,
    rendererMatches = renderer_matches,
    rendererClassAccepted = renderer_class_accepted,
    allOutputSurfaces = all_surfaces,
  }
  local passed = true
  for _, v in pairs(checks) do if not v then passed = false end end

  return {
    mode = mode,
    shellPid = pid,
    renderers = renderers,
    softwareRendererObserved = software,
    hardwareRendererObserved = (#renderers > 0 and not software),
    softwareOverrides = overrides,
    contextLogDigest = sha256.hex(log),
    requiredRendererTokens = json.array(renderer_tokens),
    notificationsRequired = require_notifications == true,
    outputs = surfaces,
    checks = checks,
    passed = passed,
    limits = "VM rendering is not hardware proof. Notification surfaces require a live popup; this collector sends none.",
  }
end

if (... == "__tam_collect_session_runtime_module__") then
  return M
end

io.stderr:write("collect-session-runtime: live collection requires --generation --commands --shell --plugins --report\n")
os.exit(2)
