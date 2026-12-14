#!/usr/bin/env luajit
-- Private D-Bus child for the opt-in GTK portal test; never run in a user bus.

local bit = require("bit")
local ffi = require("ffi")

local FIXDIR
do
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  ffi.cdef[[ char *realpath(const char *path, char *resolved_path); void free(void *ptr); ]]
  local r = src and ffi.C.realpath(src, nil) or nil
  local resolved = r ~= nil and ffi.string(r) or (src or ".")
  if r ~= nil then ffi.C.free(r) end
  FIXDIR = resolved:match("^(.*)/[^/]+$") or "."
  local home = os.getenv("HOME") or ""
  package.path = FIXDIR .. "/?.lua;" .. FIXDIR .. "/../../../libtam/lua/?.lua;"
    .. (home ~= "" and (home .. "/.local/share/tamlinux/lua/?.lua;") or "")
    .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
end

local json = require("tam.json")
local P = require("tam.posix")
local portal_exit = require("portal_exit")

pcall(ffi.cdef, "struct pollfd { int fd; short events; short revents; };")
pcall(ffi.cdef, "struct timespec { long tv_sec; long tv_nsec; };")
ffi.cdef[[
  int poll(struct pollfd *fds, unsigned long nfds, int timeout);
  int clock_gettime(int clk_id, struct timespec *tp);
  int nanosleep(const struct timespec *req, struct timespec *rem);
  int pipe(int pipefd[2]);
  int open(const char *pathname, int flags, ...);
  int dup2(int oldfd, int newfd);
  int close(int fd);
  long read(int fd, void *buf, unsigned long count);
  int fork(void);
  int execvp(const char *file, char *const argv[]);
  void _exit(int status);
  int waitpid(int pid, int *status, int options);
  int kill(int pid, int sig);
]]

local root = arg[1]
local dark, light = arg[2], arg[3]
local palettes = assert(json.decode(arg[4]))

local function monotonic()
  local ts = ffi.new("struct timespec")
  ffi.C.clock_gettime(1, ts)
  return tonumber(ts.tv_sec) + tonumber(ts.tv_nsec) * 1e-9
end

local function sleep_s(s)
  local ts = ffi.new("struct timespec")
  ts.tv_sec = math.floor(s)
  ts.tv_nsec = math.floor((s - math.floor(s)) * 1e9)
  ffi.C.nanosleep(ts, nil)
end

local function run(argv)
  local r = P.run(argv, { timeout = 12 })
  if not r or r.code ~= 0 then
    error("command failed: " .. table.concat(argv, " ") .. ": " .. (r and r.stderr or ""))
  end
  return (r.stdout:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function resolve_path(p)
  local r = ffi.C.realpath(p, nil)
  if r ~= nil then
    local s = ffi.string(r)
    ffi.C.free(r)
    return s
  end
  return p
end

local function stop_hyprland_portal()
  if portal_exit.exits_cleanly(portal_exit.installed_version_text()) then return end
  local ok, reply = pcall(run, {
    "dbus-send", "--session", "--print-reply=literal", "--dest=org.freedesktop.DBus",
    "/org/freedesktop/DBus", "org.freedesktop.DBus.GetConnectionUnixProcessID",
    "string:org.freedesktop.impl.portal.desktop.hyprland",
  })
  if not ok then return end
  local pid = tonumber(reply:match("(%d+)%s*$"))
  if pid then ffi.C.kill(pid, 9) end
end

local function verify_isolation()
  local profile = resolve_path(root .. "/profile")
  local config = resolve_path(root .. "/config")
  if os.getenv("DCONF_PROFILE") ~= profile or os.getenv("XDG_CONFIG_HOME") ~= config then
    error("private profile and configuration are required")
  end
  if P.read_file(profile) ~= "user-db:tamprobe\n" then
    error("expected a unique temporary dconf database")
  end
  local wd = os.getenv("WAYLAND_DISPLAY") or ""
  if (os.getenv("DBUS_SESSION_BUS_ADDRESS") or "") == "" or not P.exists(root .. "/run/" .. wd) then
    error("private bus and compositor are required")
  end
end

verify_isolation()
run({ "gsettings", "set", "org.gnome.desktop.interface", "color-scheme", "prefer-dark" })
local database = root .. "/config/dconf/tamprobe"
local deadline = monotonic() + 5
while not P.is_file(database) and monotonic() < deadline do sleep_s(0.05) end
if not P.is_file(database) or run({ "dconf", "read", "/org/gnome/desktop/interface/color-scheme" }) ~= "'prefer-dark'" then
  error("temporary dconf database was not initialized")
end

local services = {}
for _, name in ipairs(P.listdir("/proc") or {}) do
  if name:match("^%d+$") then
    local cmd = P.read_file("/proc/" .. name .. "/cmdline")
    if cmd and cmd:find("dconf-service", 1, true) then
      local env_raw = P.read_file("/proc/" .. name .. "/environ") or ""
      if env_raw:find("DCONF_PROFILE=" .. root .. "/profile\0", 1, true)
        and env_raw:find("XDG_CONFIG_HOME=" .. root .. "/config\0", 1, true) then
        services[#services + 1] = name
      end
    end
  end
end
if #services ~= 1 then
  error("cannot verify the private dconf service environment")
end

local log_fd = ffi.C.open(root .. "/portal.log", bit.bor(P.O_WRONLY, P.O_CREAT, P.O_TRUNC), ffi.cast("unsigned int", tonumber("600", 8)))
assert(log_fd >= 0)

local function spawn_bg(argv, out_fd, err_fd)
  local pid = ffi.C.fork()
  assert(pid >= 0)
  if pid == 0 then
    if out_fd then ffi.C.dup2(out_fd, 1) end
    if err_fd then ffi.C.dup2(err_fd, 2) end
    local cargv = ffi.new("const char*[?]", #argv + 1)
    for i = 1, #argv do cargv[i - 1] = argv[i] end
    cargv[#argv] = nil
    ffi.C.execvp(argv[1], ffi.cast("char* const*", cargv))
    ffi.C._exit(127)
  end
  return pid
end

local portal_pid = spawn_bg({ "/usr/lib/xdg-desktop-portal" }, log_fd, log_fd)
local app_pid = nil
local pipe_fds = ffi.new("int[2]")
assert(ffi.C.pipe(pipe_fds) == 0)

local ok, err = pcall(function()
  sleep_s(2)
  app_pid = spawn_bg({ root .. "/probe" }, pipe_fds[1], log_fd)
  ffi.C.close(pipe_fds[1])
  pipe_fds[1] = -1

  local buf_acc = ""
  local function read_line(timeout_s)
    local dl = monotonic() + timeout_s
    local pfd = ffi.new("struct pollfd[1]")
    pfd[0].fd = pipe_fds[0]
    pfd[0].events = 1
    local rbuf = ffi.new("char[4096]")
    while monotonic() < dl do
      local nl = buf_acc:find("\n", 1, true)
      if nl then
        local line = buf_acc:sub(1, nl - 1)
        buf_acc = buf_acc:sub(nl + 1)
        return line
      end
      if ffi.C.poll(pfd, 1, 200) > 0 then
        local n = tonumber(ffi.C.read(pipe_fds[0], rbuf, 4096))
        if n <= 0 then return nil end
        buf_acc = buf_acc .. ffi.string(rbuf, n)
      end
    end
    return nil
  end

  local function wait_color(mode, expected)
    local dl = monotonic() + 8
    while monotonic() < dl do
      local line = read_line(0.5)
      if line then
        local vals = {}
        for w in line:gmatch("%S+") do vals[#vals + 1] = w end
        if #vals == 25 and table.concat({ vals[1], vals[2], vals[3], vals[4] }, " ") == expected and vals[5] == "1" then
          local bg = palettes[mode].background
          local text_color = string.format("%.3f %.3f %.3f 1.000",
            tonumber(bg:sub(2, 3), 16) / 255, tonumber(bg:sub(4, 5), 16) / 255, tonumber(bg:sub(6, 7), 16) / 255)
          if table.concat({ vals[18], vals[19], vals[20], vals[21] }, " ") == text_color
            and table.concat({ vals[22], vals[23], vals[24], vals[25] }, " ") == text_color then
            local bounds = {}
            for i = 6, 17 do bounds[#bounds + 1] = tonumber(vals[i]) end
            return bounds
          end
        end
      end
    end
    error("portal did not deliver expected palette " .. expected)
  end

  local function verify_pixels(mode, bounds)
    sleep_s(0.2)
    local r = P.run({ "grim", "-o", "HEADLESS-1", "-t", "ppm", "-" }, { timeout = 10 })
    if not r or r.code ~= 0 then error("grim failed") end
    local image = r.stdout
    local ws, hs, hdr_end = image:match("^P6%s+(%d+)%s+(%d+)%s+255%s()")
    if not ws then error("invalid screenshot") end
    local width, height = tonumber(ws), tonumber(hs)
    local pixels = image:sub(hdr_end)
    if #pixels ~= width * height * 3 then error("invalid screenshot size") end
    local palette = palettes[mode]
    for idx, role in ipairs({ "surface", "accent", "danger" }) do
      local base = (idx - 1) * 4
      local x, y, w, h = bounds[base + 1], bounds[base + 2], bounds[base + 3], bounds[base + 4]
      if not (0 <= x and x < x + w and x + w <= width and 0 <= y and y < y + h and y + h <= height) then
        error("invalid widget bounds")
      end
      local hex = palette[role]
      local er, eg, eb = tonumber(hex:sub(2, 3), 16), tonumber(hex:sub(4, 5), 16), tonumber(hex:sub(6, 7), 16)
      local hits = 0
      for row = y, y + h - 1 do
        local start = (row * width + x) * 3 + 1
        for col = 0, w - 1 do
          local o = start + col * 3
          local pr, pg, pb = pixels:byte(o, o + 2)
          if pr == er and pg == eg and pb == eb then hits = hits + 1 end
        end
      end
      if hits < 100 then error(mode .. " " .. role .. " widget fill did not render the token") end
    end
  end

  verify_pixels("dark", wait_color("dark", dark))
  run({ "gsettings", "set", "org.gnome.desktop.interface", "color-scheme", "prefer-light" })
  verify_pixels("light", wait_color("light", light))
  if run({ "dconf", "read", "/org/gnome/desktop/interface/color-scheme" }) ~= "'prefer-light'" then
    error("temporary preference was not updated")
  end
  io.stdout:write("temporary database and dark-to-light portal change verified\n")
end)

if app_pid then ffi.C.kill(app_pid, 15); ffi.C.waitpid(app_pid, nil, 0) end
if pipe_fds[0] >= 0 then ffi.C.close(pipe_fds[0]) end
if pipe_fds[1] >= 0 then ffi.C.close(pipe_fds[1]) end
stop_hyprland_portal()
ffi.C.kill(portal_pid, 15)
ffi.C.waitpid(portal_pid, nil, 0)
ffi.C.close(log_fd)

if not ok then
  io.stderr:write(tostring(err) .. "\n")
  os.exit(1)
end
