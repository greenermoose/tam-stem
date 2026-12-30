#!/usr/bin/env lua5.5
-- Owned theme, font and branding writers. No inherited fallback.
--
-- Generated themes are published only after validation. Private journals preserve
-- original bytes and link identities before writers run, and restore on failure.

local bit = require("bit")
local ffi = require("ffi")

do
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  if src then
    ffi.cdef[[ char *realpath(const char *path, char *resolved_path); void free(void *ptr); ]]
    local r = ffi.C.realpath(src, nil)
    local resolved = r ~= nil and ffi.string(r) or src
    if r ~= nil then ffi.C.free(r) end
    local dir = resolved:match("^(.*)/[^/]+$") or "."
    local home = os.getenv("HOME") or ""
    -- Installed: <prefix>/share/tamlinux/theme/engine.lua -> ../lua/?.lua
    -- Checkout:  src/desktop/theme/engine.lua             -> ../../../../libtam/lua/?.lua
    package.path = dir .. "/../lua/?.lua;" .. dir .. "/../../../../libtam/lua/?.lua;"
      .. (home ~= "" and (home .. "/.local/share/tamlinux/lua/?.lua;") or "")
      .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
  end
end

local json = require("tam.json")
local P = require("tam.posix")
local toml = require("tam.toml")

ffi.cdef[[
  int renameat2(int olddirfd, const char *oldpath, int newdirfd, const char *newpath, unsigned int flags);
  unsigned int umask(unsigned int mask);
  int open(const char *pathname, int flags, ...);
  int close(int fd);
  int flock(int fd, int operation);
  int fork(void);
  int execvp(const char *file, char *const argv[]);
  int execvpe(const char *file, char *const argv[], char *const envp[]);
  void _exit(int status);
  int waitpid(int pid, int *status, int options);
  extern char **environ;
]]

local AT_FDCWD = -100
local RENAME_EXCHANGE = 2
local LOCK_EX = 2
local LOCK_UN = 8

local function script_resolved_dir()
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  local r = src and ffi.C.realpath(src, nil) or nil
  local resolved = r ~= nil and ffi.string(r) or (src or ".")
  if r ~= nil then ffi.C.free(r) end
  return resolved:match("^(.*)/[^/]+$") or "."
end

local ENGINE_DIR = script_resolved_dir()
local HOME = os.getenv("HOME") or ""
local CONFIG = (os.getenv("XDG_CONFIG_HOME") and os.getenv("XDG_CONFIG_HOME") ~= "")
  and os.getenv("XDG_CONFIG_HOME") or (HOME .. "/.config")
local STATE_BASE = (os.getenv("XDG_STATE_HOME") and os.getenv("XDG_STATE_HOME") ~= "")
  and os.getenv("XDG_STATE_HOME") or (HOME .. "/.local/state")
local STATE = STATE_BASE .. "/tamlinux"
local CURRENT = STATE .. "/current"
local ASSETS = (os.getenv("TAMLINUX_ASSETS_DIR") and os.getenv("TAMLINUX_ASSETS_DIR") ~= "")
  and os.getenv("TAMLINUX_ASSETS_DIR") or (P.dirname(ENGINE_DIR) .. "/assets")

local GTK_THEME_KEYS = {
  "/org/gnome/desktop/interface/color-scheme",
  "/org/gnome/desktop/interface/gtk-theme",
  "/org/gnome/desktop/interface/icon-theme",
}

local ADAPTERS = { "tmux", "gnome", "browser", "pi", "claude", "t3code", "vscode", "obsidian", "keyboard" }

local M = {
  ADAPTERS = ADAPTERS,
  stderr = io.stderr,
  gtk4_lib = "libgtk-4.so.1",
}

function M.set_paths(cfg)
  if cfg.HOME then HOME = cfg.HOME end
  if cfg.CONFIG then CONFIG = cfg.CONFIG end
  if cfg.STATE then STATE = cfg.STATE end
  if cfg.CURRENT then CURRENT = cfg.CURRENT end
  if cfg.ASSETS then ASSETS = cfg.ASSETS end
end

-- Helpers
local function rand_hex(nbytes)
  nbytes = nbytes or 16
  local f = assert(io.open("/dev/urandom", "rb"))
  local bytes = f:read(nbytes)
  f:close()
  local out = {}
  for i = 1, #bytes do
    out[i] = string.format("%02x", bytes:byte(i))
  end
  return table.concat(out)
end

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function suffix_of(p)
  local base = P.basename(p)
  local dot = base:match("^.+()(%.[^%.]+)$")
  return dot and base:sub(dot) or ""
end

local function normpath(p)
  local is_abs = p:sub(1, 1) == "/"
  local parts = {}
  for seg in p:gmatch("[^/]+") do
    if seg == ".." then
      if #parts > 0 and parts[#parts] ~= ".." then
        parts[#parts] = nil
      elseif not is_abs then
        parts[#parts + 1] = ".."
      end
    elseif seg ~= "." then
      parts[#parts + 1] = seg
    end
  end
  local joined = table.concat(parts, "/")
  if is_abs then return "/" .. joined end
  return joined ~= "" and joined or "."
end

local function resolve_path(p, strict)
  local r = ffi.C.realpath(p, nil)
  if r ~= nil then
    local s = ffi.string(r)
    ffi.C.free(r)
    return s
  end
  if strict then
    error("cannot resolve path: " .. tostring(p))
  end
  -- Non-strict resolve (matches Python Path.resolve(strict=False)):
  -- Resolve longest existing prefix, then append remaining normalized components.
  local abs = p:sub(1, 1) == "/" and p or (P.getcwd() .. "/" .. p)
  abs = normpath(abs)
  local tail = {}
  local cur = abs
  while cur ~= "/" and cur ~= "" do
    local rr = ffi.C.realpath(cur, nil)
    if rr ~= nil then
      local base = ffi.string(rr)
      ffi.C.free(rr)
      if #tail == 0 then return base end
      local rev = {}
      for i = #tail, 1, -1 do rev[#rev + 1] = tail[i] end
      return base == "/" and ("/" .. table.concat(rev, "/")) or (base .. "/" .. table.concat(rev, "/"))
    end
    tail[#tail + 1] = P.basename(cur)
    cur = P.dirname(cur)
  end
  return abs
end

local function is_relative_to(path, base)
  local b = base:gsub("/+$", "")
  if b == "" then b = "/" end
  local p = path:gsub("/+$", "")
  if p == "" then p = "/" end
  if p == b then return true end
  if b == "/" then return p:sub(1, 1) == "/" end
  return p:sub(1, #b + 1) == b .. "/"
end

local function relative_to(path, base)
  local b = base:gsub("/+$", "")
  local p = path:gsub("/+$", "")
  if p == b then return "" end
  if b == "/" then return p:sub(2) end
  if p:sub(1, #b + 1) == b .. "/" then
    return p:sub(#b + 2)
  end
  error(path .. " is not relative to " .. base)
end

local function copy_file_mode(src, dst)
  local data, err = P.read_file(src)
  if not data then error("read failed: " .. tostring(src) .. ": " .. tostring(err)) end
  local ok, werr = P.write_file(dst, data)
  if not ok then error("write failed: " .. tostring(dst) .. ": " .. tostring(werr)) end
  local st = P.stat(src)
  if st then P.chmod(dst, st.perm) end
end
M.copy_file_mode = copy_file_mode

local function copytree(src, dst)
  local ok, err = P.makedirs(dst)
  if not ok then error("makedirs failed: " .. tostring(dst) .. ": " .. tostring(err)) end
  local entries, lerr = P.listdir(src)
  if not entries then error("listdir failed: " .. tostring(src) .. ": " .. tostring(lerr)) end
  for _, entry in ipairs(entries) do
    local s = src .. "/" .. entry
    local d = dst .. "/" .. entry
    local st = P.lstat(s)
    if st then
      if st.is_link then
        local target = assert(P.readlink(s))
        assert(P.symlink(target, d))
      elseif st.is_dir then
        copytree(s, d)
      elseif st.is_file then
        copy_file_mode(s, d)
      end
    end
  end
  local sst = P.stat(src)
  if sst then P.chmod(dst, sst.perm) end
end

local function remove_path(p)
  local st = P.lstat(p)
  if not st then return end
  if st.is_dir and not st.is_link then
    P.rmtree(p)
  else
    P.unlink(p)
  end
end

local function current_env_table()
  local env = {}
  local e = ffi.C.environ
  if e ~= nil then
    local i = 0
    while e[i] ~= nil do
      local s = ffi.string(e[i])
      local eq = s:find("=", 1, true)
      if eq then env[s:sub(1, eq - 1)] = s:sub(eq + 1) end
      i = i + 1
    end
  end
  return env
end

local function run_cmd(cmd, args, opts)
  opts = opts or {}
  local check = opts.check
  if check == nil then check = true end
  local argv = { tostring(cmd) }
  if args then
    for i = 1, #args do argv[#argv + 1] = tostring(args[i]) end
  end

  if opts.capture then
    local r = P.run(argv, { env = opts.env })
    if not r then
      if check then error("failed to execute " .. tostring(cmd)) end
      return { code = 127, stdout = "", stderr = "" }
    end
    if check and r.code ~= 0 then
      error(string.format("command %s exited with %d", tostring(cmd), r.code))
    end
    return r
  end

  -- Inherit stdio
  local pid = ffi.C.fork()
  if pid < 0 then error("fork failed") end
  if pid == 0 then
    local c_argv = ffi.new("const char*[?]", #argv + 1)
    for i = 1, #argv do c_argv[i - 1] = argv[i] end
    c_argv[#argv] = nil
    if opts.env then
      local pairs_list = {}
      for k, v in pairs(opts.env) do pairs_list[#pairs_list + 1] = k .. "=" .. tostring(v) end
      local c_env = ffi.new("const char*[?]", #pairs_list + 1)
      for i = 1, #pairs_list do c_env[i - 1] = pairs_list[i] end
      c_env[#pairs_list] = nil
      ffi.C.execvpe(argv[1], ffi.cast("char* const*", c_argv), ffi.cast("char* const*", c_env))
    else
      ffi.C.execvp(argv[1], ffi.cast("char* const*", c_argv))
    end
    ffi.C._exit(127)
  end
  local status = ffi.new("int[1]")
  ffi.C.waitpid(pid, status, 0)
  local st = status[0]
  local code = bit.band(bit.rshift(st, 8), 0xff)
  if bit.band(st, 0x7f) ~= 0 then
    code = -bit.band(st, 0x7f)
  end
  if check and code ~= 0 then
    error(string.format("command %s exited with %d", tostring(cmd), code))
  end
  return { code = code, stdout = "", stderr = "" }
end

local function which_cmd(name)
  local path = os.getenv("PATH") or ""
  for dir in path:gmatch("[^:]+") do
    local cand = dir .. "/" .. name
    local st = P.stat(cand)
    if st and st.is_file and bit.band(st.mode, tonumber("111", 8)) ~= 0 then
      return cand
    end
  end
  return nil
end

local function gtk_read(executable)
  local values = {}
  for _, key in ipairs(GTK_THEME_KEYS) do
    local r = run_cmd(executable, { "read", key }, { capture = true })
    if #r.stdout > 65536 then
      error("GTK value exceeds limit")
    end
    local val = trim(r.stdout)
    values[key] = val ~= "" and val or json.null
  end
  return values
end

local function valid_name(value)
  local v = tostring(value):gsub("<[^>]+>", ""):lower():gsub(" ", "-")
  if #v < 1 or #v > 128 or not v:match("^[a-z0-9_][a-z0-9._+-]*$") then
    error("invalid theme name")
  end
  return v
end

local function atomic(path, data, link)
  local parent = P.dirname(path)
  assert(P.makedirs(parent))
  local tmp = parent .. "/." .. P.basename(path) .. "." .. rand_hex(16)
  local ok, err = pcall(function()
    if link ~= nil then
      assert(P.symlink(tostring(link), tmp))
    else
      assert(P.write_file(tmp, data))
    end
    assert(P.rename(tmp, path))
  end)
  P.unlink(tmp)
  if not ok then error(err, 0) end
end

local function publish_theme_directory(stage, destination, archive)
  assert(P.makedirs(P.dirname(destination)))
  local tmp = P.dirname(destination) .. "/.theme-publish-" .. rand_hex(16)
  copytree(stage, tmp)
  local exchanged = false
  local ok, result = pcall(function()
    if not P.exists(destination) and not P.is_link(destination) then
      assert(P.rename(tmp, destination))
      return nil
    end
    if ffi.C.renameat2(AT_FDCWD, tmp, AT_FDCWD, destination, RENAME_EXCHANGE) ~= 0 then
      error("atomic theme exchange failed: " .. P.strerror())
    end
    exchanged = true
    local tst = P.lstat(tmp)
    if tst and tst.is_dir and not tst.is_link then
      archive = archive or (STATE .. "/theme-generations/retired-" .. rand_hex(16))
      assert(P.makedirs(P.dirname(archive)))
      assert(P.rename(tmp, archive))
      return archive
    end
    remove_path(tmp)
    return nil
  end)
  if not exchanged then
    remove_path(tmp)
  end
  if not ok then error(result, 0) end
  return result
end

local function selected()
  local path = CURRENT .. "/theme.name"
  if P.exists(path) then
    return valid_name(trim(assert(P.read_file(path))))
  end
  return "tokyo-night"
end

-- Journal
local Journal = {}
Journal.__index = Journal

function Journal.new(kind, paths, dconf)
  local base = STATE .. "/settings-recovery"
  assert(P.makedirs(base))
  local dir = assert(P.mkdtemp(kind .. ".", base))
  local self = setmetatable({
    directory = dir,
    entries = {},
    retired_theme = nil,
    dconf = dconf,
    gtk_before = dconf and gtk_read(dconf) or nil,
    gtk_after_failure = nil,
  }, Journal)

  local seen = {}
  local idx = 0
  for _, path in ipairs(paths) do
    local ps = tostring(path)
    if not seen[ps] then
      seen[ps] = true
      local present = P.exists(ps) or P.is_link(ps)
      local entry = { path = ps, present = present }
      if present then
        local saved = dir .. "/" .. tostring(idx)
        if P.is_link(ps) then
          entry.symlink = assert(P.readlink(ps))
        end
        if P.is_dir(ps) then
          copytree(ps, saved)
          entry.directory = true
        elseif P.exists(ps) then
          copy_file_mode(ps, saved)
        end
        entry.saved = P.exists(saved) and tostring(idx) or json.null
      end
      self.entries[#self.entries + 1] = entry
      idx = idx + 1
    end
  end
  self:status("prepared")
  return self
end

function Journal:status(st)
  local payload = {
    schema = 1,
    status = st,
    files = json.array(self.entries),
  }
  if self.gtk_before ~= nil then payload.gtkBefore = self.gtk_before end
  if self.gtk_after_failure ~= nil then payload.gtkAfterFailure = self.gtk_after_failure end
  if self.retired_theme ~= nil then payload.retiredTheme = tostring(self.retired_theme) end
  atomic(self.directory .. "/manifest.json", json.encode(payload, { indent = 2 }) .. "\n")
end

local function gtk_equal(a, b)
  for _, k in ipairs(GTK_THEME_KEYS) do
    if a[k] ~= b[k] then return false end
  end
  return true
end

function Journal:restore()
  local later = self.directory .. "/after-failure"
  assert(P.makedirs(later, tonumber("700", 8)))
  P.chmod(later, tonumber("700", 8))

  for i, entry in ipairs(self.entries) do
    local index = i - 1
    local path = entry.path
    local observed = { present = P.exists(path) or P.is_link(path) }
    if observed.present then
      local saved = later .. "/" .. tostring(index)
      if P.is_link(path) then
        observed.symlink = assert(P.readlink(path))
        assert(P.symlink(observed.symlink, saved))
        if P.is_file(path) then
          local target_saved = later .. "/" .. tostring(index) .. ".target"
          M.copy_file_mode(path, target_saved)
          observed.targetSaved = relative_to(target_saved, self.directory)
        end
      elseif P.is_dir(path) then
        copytree(path, saved)
        observed.directory = true
      else
        M.copy_file_mode(path, saved)
      end
      observed.saved = relative_to(saved, self.directory)
    end
    entry.afterFailure = observed

    if entry.symlink ~= nil and not entry.directory then
      local target = entry.symlink
      if target:sub(1, 1) ~= "/" then
        target = P.dirname(path) .. "/" .. target
      end
      local target_state = { present = P.exists(target) }
      if P.is_file(target) then
        if observed.symlink == entry.symlink and observed.targetSaved then
          target_state.saved = observed.targetSaved
        else
          local target_saved = later .. "/" .. tostring(index) .. ".original-target"
          copy_file_mode(target, target_saved)
          target_state.saved = relative_to(target_saved, self.directory)
        end
      end
      entry.originalTargetAfterFailure = target_state
    end
  end

  if self.dconf then
    self.gtk_after_failure = gtk_read(self.dconf)
  end
  self:status("restoring-after-failure")

  for i = #self.entries, 1, -1 do
    local entry = self.entries[i]
    local path = entry.path
    remove_path(path)
    if entry.present then
      assert(P.makedirs(P.dirname(path)))
      if entry.symlink ~= nil then
        atomic(path, nil, entry.symlink)
      elseif entry.directory then
        copytree(self.directory .. "/" .. entry.saved, path)
      else
        copy_file_mode(self.directory .. "/" .. entry.saved, path)
      end
    end
  end

  if self.dconf then
    for key, value in pairs(self.gtk_before) do
      if value == json.null or value == nil then
        run_cmd(self.dconf, { "reset", key })
      else
        run_cmd(self.dconf, { "write", key, value })
      end
    end
    if not gtk_equal(gtk_read(self.dconf), self.gtk_before) then
      error("GTK settings were not restored")
    end
  end

  for _, entry in ipairs(self.entries) do
    if entry.symlink ~= nil and not entry.directory then
      local path = entry.path
      local saved = entry.saved
      if saved and saved ~= json.null then
        local original = self.directory .. "/" .. saved
        local st_p = P.stat(path)
        local st_o = P.stat(original)
        if (not st_p or not st_p.is_file)
          or (P.read_file(path) ~= P.read_file(original))
          or (st_p.perm ~= st_o.perm) then
          error("symlink target changed during theme apply: " .. path)
        end
      elseif P.exists(path) then
        error("previously unavailable symlink target now exists: " .. path)
      end
    end
  end

  self:status("restored-after-failure")
end

local function with_transaction(kind, paths, dconf, fn)
  local journal = Journal.new(kind, paths, dconf)
  local ok, err = pcall(fn, journal)
  if not ok then
    local rok, rerr = pcall(function() journal:restore() end)
    if not rok then
      error(string.format("operation failed: %s; recovery incomplete: %s; inspect journal %s",
        tostring(err), tostring(rerr), journal.directory))
    end
    error(err, 0)
  end
  journal:status("completed")
end

local function themes()
  local seen = {}
  local out = {}
  for _, base in ipairs({ ASSETS .. "/themes", CONFIG .. "/tamlinux/themes" }) do
    if P.is_dir(base) then
      for _, entry in ipairs(P.listdir(base) or {}) do
        if not seen[entry] and P.is_dir(base .. "/" .. entry)
          and #entry <= 128 and entry:match("^[a-z0-9_][a-z0-9._+-]*$") then
          seen[entry] = true
          out[#out + 1] = entry
        end
      end
    end
  end
  table.sort(out)
  return out
end

local function sync_shell()
  pcall(run_cmd, "tam-shell", { "-q", "theme", "reload" }, { check = false })
end

local RESTRICTED_NAMES = {
  ["alacritty.toml"] = true, ["foot.ini"] = true, ["ghostty.conf"] = true,
  ["kitty.conf"] = true, ["vscode.json"] = true,
}

local function stage_tree(source, destination, restricted)
  assert(P.makedirs(destination))
  for _, item_name in ipairs(P.listdir(source) or {}) do
    if item_name:sub(1, 1) ~= "." then
      local item = source .. "/" .. item_name
      local lst = P.lstat(item)
      local skip = false
      if restricted and (
        (lst and lst.is_link)
        or suffix_of(item_name) == ".lua"
        or RESTRICTED_NAMES[item_name]
      ) then
        skip = true
      end
      if not skip then
        local target = destination .. "/" .. item_name
        if P.is_dir(item) then
          stage_tree(item, target, restricted)
        elseif P.is_file(item) then
          local data = assert(P.read_file(item))
          assert(P.write_file(target, data))
        end
      end
    end
  end
end

local function application_paths()
  local claude_dir = (os.getenv("CLAUDE_CONFIG_DIR") and os.getenv("CLAUDE_CONFIG_DIR") ~= "")
    and os.getenv("CLAUDE_CONFIG_DIR") or (HOME .. "/.claude")
  local t3_dir = (os.getenv("T3CODE_HOME") and os.getenv("T3CODE_HOME") ~= "")
    and os.getenv("T3CODE_HOME") or (HOME .. "/.t3")
  local paths = {
    CONFIG .. "/gtk-4.0/gtk.css",
    CONFIG .. "/Code/User/settings.json",
    CONFIG .. "/Code - Insiders/User/settings.json",
    CONFIG .. "/VSCodium/User/settings.json",
    CONFIG .. "/Cursor/User/settings.json",
  }
  for _, base in ipairs({ ".vscode", ".vscode-insiders", ".vscode-oss", ".cursor" }) do
    for _, leaf in ipairs({ "tam-theme", "extensions.json", ".obsolete" }) do
      paths[#paths + 1] = HOME .. "/" .. base .. "/extensions/" .. leaf
    end
  end
  paths[#paths + 1] = HOME .. "/.pi/agent/themes/tam-system.json"
  paths[#paths + 1] = HOME .. "/.pi/agent/settings.json"
  paths[#paths + 1] = claude_dir .. "/themes/tamlinux.json"
  paths[#paths + 1] = claude_dir .. "/settings.json"
  paths[#paths + 1] = t3_dir .. "/userdata/themes/tamlinux.json"

  local obsidian = CONFIG .. "/obsidian/obsidian.json"
  if P.exists(obsidian) then
    local data = json.decode(assert(P.read_file(obsidian)))
    if type(data) == "table" and type(data.vaults) == "table" then
      for _, v in pairs(data.vaults) do
        if type(v) == "table" and type(v.path) == "string" then
          paths[#paths + 1] = v.path .. "/.obsidian/themes/Tamlinux"
        end
      end
    end
  end
  return paths
end

local function gtk4_media_supported()
  local ok, res = pcall(function()
    ffi.cdef[[
      unsigned int gtk_get_major_version(void);
      unsigned int gtk_get_minor_version(void);
    ]]
    local gtk = ffi.load(M.gtk4_lib)
    local maj = tonumber(gtk.gtk_get_major_version())
    local min = tonumber(gtk.gtk_get_minor_version())
    return (maj > 4) or (maj == 4 and min >= 20)
  end)
  return ok and res or false
end
M.gtk4_media_supported = gtk4_media_supported

local function tamarack_colors(variant)
  if variant ~= "dark" and variant ~= "light" then
    error("invalid Tamarack variant")
  end
  local parsed = assert(toml.decode(assert(P.read_file(ASSETS .. "/tamarack.toml"))))
  local tokens = parsed[variant]
  if type(tokens) ~= "table" then error("invalid Tamarack colour token") end
  local required = { "background", "surface", "foreground", "muted", "primary", "accent", "danger", "info" }
  for _, key in ipairs(required) do
    local val = tokens[key]
    if type(val) ~= "string" or not val:match("^#[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]$") then
      error("invalid Tamarack colour token")
    end
  end
  local function luminance(color)
    local r = tonumber(color:sub(2, 3), 16) / 255
    local g = tonumber(color:sub(4, 5), 16) / 255
    local b = tonumber(color:sub(6, 7), 16) / 255
    local function lin(v) return v <= 0.04045 and (v / 12.92) or (((v + 0.055) / 1.055) ^ 2.4) end
    return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
  end
  local function contrast(a, b)
    local la, lb = luminance(a), luminance(b)
    if la > lb then la, lb = lb, la end
    return (lb + 0.05) / (la + 0.05)
  end
  for _, fg in ipairs({ "foreground", "muted", "primary", "accent", "danger", "info" }) do
    for _, bg in ipairs({ "background", "surface" }) do
      if contrast(tokens[fg], tokens[bg]) < 4.5 then
        error(string.format("Tamarack contrast fails for %s on %s", fg, bg))
      end
    end
  end
  if contrast(tokens.background, tokens.accent) < 4.5 then
    error("Tamarack accent fill has insufficient contrast")
  end
  local ordered = {
    { "mode", variant },
    { "background", tokens.background },
    { "surface", tokens.surface },
    { "foreground", tokens.foreground },
    { "dark_background", tokens.surface },
    { "lighter_background", tokens.surface },
    { "dark_foreground", tokens.muted },
    { "light_foreground", tokens.foreground },
    { "accent_text", tokens.background },
    { "bright_foreground", tokens.foreground },
    { "muted", tokens.muted },
    { "accent", tokens.accent },
    { "selection", tokens.accent },
    { "hyprland_active_border", tokens.primary },
    { "hyprland_inactive_border", tokens.muted },
    { "selection_background", tokens.accent },
    { "selection_foreground", tokens.background },
    { "red", tokens.danger },
    { "green", tokens.primary },
    { "yellow", tokens.accent },
    { "blue", tokens.info },
    { "cyan", tokens.info },
    { "magenta", tokens.danger },
    { "orange", tokens.accent },
    { "brown", tokens.muted },
    { "bright_red", tokens.danger },
    { "bright_green", tokens.primary },
    { "bright_yellow", tokens.accent },
    { "bright_blue", tokens.info },
    { "bright_cyan", tokens.info },
    { "bright_magenta", tokens.danger },
  }
  local lines = {}
  for _, pair in ipairs(ordered) do
    lines[#lines + 1] = string.format('%s = "%s"\n', pair[1], pair[2])
  end
  return table.concat(lines)
end

local function prepare_gtk4_pair(stage, theme)
  if theme ~= "tamarack-dark" and theme ~= "tamarack-light" then
    return false
  end
  local other = theme:sub(-4) == "dark" and "tamarack-light" or "tamarack-dark"
  local overrides = {
    CONFIG .. "/tamlinux/themed/gtk4.css.tpl",
    CONFIG .. "/tamlinux/themed/gtk4-adaptive.css.tpl",
    CONFIG .. "/tamlinux/themes/" .. theme .. "/gtk4.css",
    CONFIG .. "/tamlinux/themes/" .. other .. "/gtk4.css",
    CONFIG .. "/tamlinux/themes/" .. theme .. "/gtk4-adaptive.css",
    CONFIG .. "/tamlinux/themes/" .. other .. "/gtk4-adaptive.css",
  }
  for _, p in ipairs(overrides) do
    if P.exists(p) or P.is_link(p) then return false end
  end
  local scratch = assert(P.mkdtemp("gtk4-pair-", STATE .. "/theme-generations"))
  local ok, err = pcall(function()
    assert(P.write_file(scratch .. "/colors.toml", tamarack_colors(other:sub(10))))
    local user = CONFIG .. "/tamlinux/themes/" .. other
    if P.is_dir(user) then
      stage_tree(user, scratch, P.exists(user .. "/.git"))
    end
    run_cmd("tam-theme-colors-from-alacritty", { scratch })
    local env = current_env_table()
    env.TAMLINUX_THEME_STAGE = scratch
    run_cmd("tam-theme-set-templates", {}, { env = env })
    local current_css = assert(P.read_file(stage .. "/gtk4.css"))
    local other_css = assert(P.read_file(scratch .. "/gtk4.css"))
    if current_css:find("{{", 1, true) or other_css:find("{{", 1, true) then
      error("unresolved GTK 4 palette template")
    end
    local styles = {}
    styles[theme:sub(10)] = current_css
    styles[other:sub(10)] = other_css
    local out = string.format("@media (prefers-color-scheme: dark) {\n%s\n}\n@media (prefers-color-scheme: light) {\n%s\n}\n",
      styles.dark, styles.light)
    assert(P.write_file(stage .. "/gtk4-adaptive.css", out))
  end)
  P.rmtree(scratch)
  if not ok then error(err, 0) end
  return true
end

local function apply_gtk4_link(enabled)
  local path = CONFIG .. "/gtk-4.0/gtk.css"
  local target = CURRENT .. "/theme/gtk4-adaptive.css"
  local owned = P.is_link(path) and P.readlink(path) == target
  if not enabled then
    if owned then P.unlink(path) end
    return
  end
  if owned then return end
  assert(P.makedirs(P.dirname(path)))
  if P.exists(path) or P.is_link(path) then
    M.stderr:write("GTK 4: preserving existing personal stylesheet " .. path .. "\n")
    return
  end
  local ok = P.symlink(target, path)
  if not ok then
    M.stderr:write("GTK 4: preserving existing personal stylesheet " .. path .. "\n")
  end
end

local function make_tamarack_surfaces_opaque(stage, user, colors)
  local path = stage .. "/shell.toml"
  if not P.is_file(path) or P.exists(user .. "/shell.toml") then
    return
  end
  local sections = {
    tooltip = true, launcher = true, menu = true,
    polkit = true, lock = true, ["image-picker"] = true,
  }
  local text = assert(P.read_file(path))
  local out = {}
  local cur_sec = nil
  for line in (text .. "\n"):gmatch("(.-)\n") do
    local sec = line:match("^%[([^%]]+)%]%s*$")
    if sec then
      cur_sec = sec
      out[#out + 1] = line
    elseif cur_sec and sections[cur_sec] and not P.exists(user .. "/shell." .. cur_sec .. ".toml") then
      local l = line
      l = l:gsub("^(background%-alpha%s*=%s*)[0-9%.]+", "%11.0")
      l = l:gsub("^(scrim%-alpha%s*=%s*)[0-9%.]+", "%11.0")
      if cur_sec == "launcher" or cur_sec == "menu" then
        l = l:gsub('^(selected%-background%s*=%s*)"[^"]*"', '%1"' .. colors.surface .. '"')
        l = l:gsub("^(selected%-background%-alpha%s*=%s*)[0-9%.]+", "%11.0")
      end
      out[#out + 1] = l
    else
      out[#out + 1] = line
    end
  end
  -- Strip the extra trailing newline we added for gmatch if original didn't end with one
  local result = table.concat(out, "\n")
  if text:sub(-1) ~= "\n" then
    result = result:sub(1, -2)
  end
  assert(P.write_file(path, result))
end

local TEMPLATE_SUFFIXES = {
  [".toml"] = true, [".ini"] = true, [".json"] = true, [".conf"] = true,
  [".lua"] = true, [".theme"] = true, [".css"] = true, [".micro"] = true,
}

local function set_theme(value, refresh, apply)
  if apply == nil then apply = true end
  local theme = valid_name(value)
  local builtin = ASSETS .. "/themes/" .. theme
  local user = CONFIG .. "/tamlinux/themes/" .. theme
  if not P.is_dir(builtin) and not P.is_dir(user) then
    error(string.format("theme '%s' does not exist", theme))
  end
  local generations = STATE .. "/theme-generations"
  assert(P.makedirs(generations))
  local stage = assert(P.mkdtemp(theme .. ".", generations))
  local published = false
  local ok, err = pcall(function()
    if P.is_dir(builtin) then stage_tree(builtin, stage, false) end
    if theme == "tamarack-dark" or theme == "tamarack-light" then
      assert(P.write_file(stage .. "/colors.toml", tamarack_colors(theme:sub(10))))
    end
    if P.is_dir(user) then
      local restricted = P.exists(user .. "/.git")
      stage_tree(user, stage, restricted)
      if restricted and not P.exists(stage .. "/colors.toml")
        and P.is_file(user .. "/alacritty.toml") and not P.is_link(user .. "/alacritty.toml") then
        local scratch = assert(P.mkdtemp("tam-alac-"))
        local sok, serr = pcall(function()
          assert(P.write_file(scratch .. "/alacritty.toml", assert(P.read_file(user .. "/alacritty.toml"))))
          run_cmd("tam-theme-colors-from-alacritty", { scratch })
          if P.exists(scratch .. "/colors.toml") then
            assert(P.write_file(stage .. "/colors.toml", assert(P.read_file(scratch .. "/colors.toml"))))
          end
        end)
        P.rmtree(scratch)
        if not sok then error(serr, 0) end
      end
    end

    run_cmd("tam-theme-colors-from-alacritty", { stage })
    local colors, cerr = toml.decode(assert(P.read_file(stage .. "/colors.toml")))
    if not colors then error("invalid colors.toml: " .. tostring(cerr)) end
    for _, key in ipairs({ "background", "foreground" }) do
      local fallback = key == "background" and "color0" or "color7"
      local val = colors[key] or colors[fallback] or ""
      if type(val) ~= "string" or not val:match("^#[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]$") then
        error("theme requires a valid foreground and background")
      end
    end

    local env = current_env_table()
    env.TAMLINUX_THEME_STAGE = stage
    run_cmd("tam-theme-set-templates", {}, { env = env })

    if (theme == "tamarack-dark" or theme == "tamarack-light")
      and type(colors.surface) == "string"
      and colors.surface:match("^#[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]$") then
      make_tamarack_surfaces_opaque(stage, user, colors)
    end

    local offline = (os.getenv("TAMLINUX_THEME_OFFLINE") or "") ~= ""
    local gtk4_pair = false
    if apply and not offline then
      local gok, gres = pcall(M.prepare_gtk4_pair, stage, theme)
      if gok then
        gtk4_pair = gres
      else
        M.stderr:write("GTK 4: adaptive palette unavailable; preserving theme switch: " .. tostring(gres) .. "\n")
      end
    elseif apply and offline then
      local link = CONFIG .. "/gtk-4.0/gtk.css"
      local previous = CURRENT .. "/theme/gtk4-adaptive.css"
      if P.is_link(link) and P.readlink(link) == previous and P.is_file(previous)
        and not P.exists(stage .. "/gtk4-adaptive.css") then
        assert(P.write_file(stage .. "/gtk4-adaptive.css", assert(P.read_file(previous))))
      end
    end

    for _, entry in ipairs(P.listdir(stage) or {}) do
      local item = stage .. "/" .. entry
      if TEMPLATE_SUFFIXES[suffix_of(entry)] and P.is_file(item) then
        local txt = assert(P.read_file(item))
        if txt:find("{{", 1, true) then
          error("unresolved template in " .. entry)
        end
      end
    end

    local gtk4_link = CONFIG .. "/gtk-4.0/gtk.css"
    local gtk4_target = CURRENT .. "/theme/gtk4-adaptive.css"
    local gtk4_was_owned = P.is_link(gtk4_link) and P.readlink(gtk4_link) == gtk4_target
    local previous_gtk4 = (gtk4_was_owned and P.is_file(gtk4_target)) and P.read_file(gtk4_target) or nil
    if not apply and gtk4_was_owned and not P.exists(stage .. "/gtk4-adaptive.css") then
      prepare_gtk4_pair(stage, theme)
      if not P.exists(stage .. "/gtk4-adaptive.css") and previous_gtk4 ~= nil then
        assert(P.write_file(stage .. "/gtk4-adaptive.css", previous_gtk4))
      end
    end

    local paths = { CURRENT .. "/theme", CURRENT .. "/theme.name" }
    if apply then
      for _, p in ipairs(application_paths()) do paths[#paths + 1] = p end
    end

    local dconf = nil
    if apply and not offline and (os.getenv("DBUS_SESSION_BUS_ADDRESS") or "") ~= "" then
      local backend = os.getenv("GSETTINGS_BACKEND") or "dconf"
      if backend ~= "" and backend ~= "dconf" then
        error("cannot preserve GNOME settings with this GSettings backend")
      end
      dconf = which_cmd("dconf")
      if not dconf or dconf:sub(1, 1) ~= "/" then
        error("dconf is required to preserve GNOME settings")
      end
    end

    with_transaction("theme", paths, dconf, function(journal)
      local planned_archive = generations .. "/retired-" .. rand_hex(16)
      journal.retired_theme = planned_archive
      journal:status("prepared")
      journal.retired_theme = publish_theme_directory(stage, CURRENT .. "/theme", planned_archive)
      atomic(CURRENT .. "/theme.name", theme .. "\n")

      if apply and not offline then
        local gtk4_supported = gtk4_pair and M.gtk4_media_supported() or false
        if (theme == "tamarack-dark" or theme == "tamarack-light") and not gtk4_pair then
          M.stderr:write("GTK 4: personal or unavailable theme styles are not replaced.\n")
        elseif gtk4_pair and not gtk4_supported then
          M.stderr:write("GTK 4: adaptive colours need GTK 4.20 or newer.\n")
        end
        apply_gtk4_link(gtk4_pair and gtk4_supported)
        local jenv = current_env_table()
        jenv.TAMLINUX_THEME_JOURNALED = "1"
        for _, adapter in ipairs(ADAPTERS) do
          run_cmd("tam-theme-set-" .. adapter, {}, { env = jenv })
        end
        for _, app in ipairs({ "terminal", "compositor", "btop", "opencode", "helix" }) do
          run_cmd("tam-restart-" .. app, {}, { check = false })
        end
        run_cmd("tam-hook", { "theme-set", theme })
      end
    end)

    published = true
    local gtk4_owned = P.is_link(gtk4_link) and P.readlink(gtk4_link) == gtk4_target
    local current_gtk4 = (gtk4_owned and P.is_file(gtk4_target)) and P.read_file(gtk4_target) or nil
    if apply and not offline and (gtk4_owned or gtk4_was_owned) and previous_gtk4 ~= current_gtk4 then
      M.stderr:write("GTK 4: restart already-open applications to load changed theme colours.\n")
    end
    if apply then M.sync_shell() end
  end)

  if not ok then
    if not published then remove_path(stage) end
    if apply then M.sync_shell() end
    error(err, 0)
  end
end

local function sync_state()
  set_theme(selected(), false, false)
end

local function install_theme(url)
  if not url or url == "" then
    url = trim(run_cmd("tam-prompt", { "input", "--placeholder=Git repo URL" }, { capture = true }).stdout)
  end
  if not url or url == "" then return end
  local valid_url = url:match("^https://%S+$") ~= nil
    or url:match("^[a-zA-Z0-9._-]+@[a-zA-Z0-9.-]+:%S+$") ~= nil
  if not valid_url or url:lower():find("omarchy.org", 1, true) then
    error("expected an independent HTTPS or SSH git URL")
  end
  local leaf = url:match("([^/]+)$") or url
  if leaf:sub(-4) == ".git" then leaf = leaf:sub(1, -5) end
  leaf = leaf:gsub("^tamlinux%-", ""):gsub("^omarchy%-", ""):gsub("%-theme$", "")
  local theme = valid_name(leaf)
  local base = CONFIG .. "/tamlinux/themes"
  assert(P.makedirs(base))
  local destination = base .. "/" .. theme
  if P.exists(destination) or P.is_link(destination) then
    error("theme already exists; preserve/remove it before replacement")
  end
  local scratch = assert(P.mkdtemp(".install-", base))
  local ok, err = pcall(function()
    local clone = scratch .. "/theme"
    run_cmd("git", { "-c", "protocol.ext.allow=never", "-c", "protocol.file.allow=never", "clone", "--", url, clone })
    assert(P.rename(clone, destination))
  end)
  P.rmtree(scratch)
  if not ok then error(err, 0) end
  set_theme(theme)
end

-- Strict minimal XML parser/serializer for fontconfig/fonts.conf
local function xml_escape(s)
  return (s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

local function xml_unescape(s)
  return (s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&apos;", "'"):gsub("&amp;", "&"))
end

local function xml_parse(src)
  local pos = 1
  local len = #src

  local function skip_ws()
    while pos <= len and src:sub(pos, pos):match("%s") do pos = pos + 1 end
  end

  local function parse_attrs()
    local attrs = {}
    local order = {}
    while true do
      skip_ws()
      if pos > len then error("unterminated tag") end
      local c = src:sub(pos, pos)
      if c == ">" or c == "/" then break end
      local k, eq_end = src:match("^([A-Za-z_:][A-Za-z0-9_.:%-]*)%s*=%s*()", pos)
      if not k then error("invalid XML attribute at " .. pos) end
      pos = eq_end
      local q = src:sub(pos, pos)
      if q ~= '"' and q ~= "'" then error("expected quoted attribute value at " .. pos) end
      pos = pos + 1
      local close = src:find(q, pos, true)
      if not close then error("unterminated attribute value") end
      local v = xml_unescape(src:sub(pos, close - 1))
      attrs[k] = v
      order[#order + 1] = k
      pos = close + 1
    end
    return attrs, order
  end

  local function parse_node()
    if src:sub(pos, pos + 3) == "<!--" then
      local endp = src:find("-->", pos + 4, true)
      if not endp then error("unterminated XML comment") end
      local body = src:sub(pos + 4, endp - 1)
      pos = endp + 3
      return { kind = "comment", text = body }
    end
    if src:sub(pos, pos) ~= "<" then error("expected '<' at " .. pos) end
    pos = pos + 1
    local tag, next_pos = src:match("^([A-Za-z_:][A-Za-z0-9_.:%-]*)()", pos)
    if not tag then error("invalid tag name at " .. pos) end
    pos = next_pos
    local attrs, attr_order = parse_attrs()
    local node = { kind = "elem", tag = tag, attrs = attrs, attr_order = attr_order, children = {} }
    if src:sub(pos, pos + 1) == "/>" then
      pos = pos + 2
      return node
    end
    if src:sub(pos, pos) ~= ">" then error("expected '>' at " .. pos) end
    pos = pos + 1

    while pos <= len do
      if src:sub(pos, pos + 1) == "</" then
        pos = pos + 2
        local ctag, cend = src:match("^([A-Za-z_:][A-Za-z0-9_.:%-]*)%s*>()", pos)
        if not ctag or ctag ~= tag then
          error("mismatched closing tag: expected </" .. tag .. ">")
        end
        pos = cend
        return node
      elseif src:sub(pos, pos) == "<" then
        node.children[#node.children + 1] = parse_node()
      else
        local lt = src:find("<", pos, true)
        if not lt then error("unclosed tag <" .. tag .. ">") end
        local txt = xml_unescape(src:sub(pos, lt - 1))
        node.children[#node.children + 1] = { kind = "text", text = txt }
        pos = lt
      end
    end
    error("unclosed tag <" .. tag .. ">")
  end

  -- Skip prolog (<?...?>, <!DOCTYPE ...>, comments, whitespace)
  while pos <= len do
    skip_ws()
    if src:sub(pos, pos + 1) == "<?" then
      local endp = src:find("?>", pos + 2, true)
      if not endp then error("unterminated processing instruction") end
      pos = endp + 2
    elseif src:sub(pos, pos + 3) == "<!--" then
      local endp = src:find("-->", pos + 4, true)
      if not endp then error("unterminated comment") end
      pos = endp + 3
    elseif src:sub(pos, pos + 1) == "<!" then
      local endp = src:find(">", pos + 2, true)
      if not endp then error("unterminated declaration") end
      pos = endp + 1
    else
      break
    end
  end

  local root = parse_node()
  skip_ws()
  while pos <= len and src:sub(pos, pos + 3) == "<!--" do
    local endp = src:find("-->", pos + 4, true)
    if not endp then error("unterminated comment") end
    pos = endp + 3
    skip_ws()
  end
  if pos <= len then error("trailing XML content at " .. pos) end
  return root
end

local function xml_serialize(node)
  if node.kind == "text" then
    return xml_escape(node.text)
  elseif node.kind == "comment" then
    return "<!--" .. node.text .. "-->"
  end
  local parts = { "<" .. node.tag }
  for _, k in ipairs(node.attr_order or {}) do
    local v = node.attrs[k]
    if v ~= nil then
      parts[#parts + 1] = string.format(' %s="%s"', k, xml_escape(v):gsub('"', "&quot;"))
    end
  end
  if not node.children or #node.children == 0 then
    parts[#parts + 1] = " />"
    return table.concat(parts)
  end
  parts[#parts + 1] = ">"
  for _, ch in ipairs(node.children) do
    parts[#parts + 1] = xml_serialize(ch)
  end
  parts[#parts + 1] = "</" .. node.tag .. ">"
  return table.concat(parts)
end

local function elem_text(node)
  local parts = {}
  for _, ch in ipairs(node.children or {}) do
    if ch.kind == "text" then parts[#parts + 1] = ch.text end
  end
  return table.concat(parts)
end

local function font_set(family)
  if not family or family == "" or family:find("[\r\n%z]") then
    error("invalid font family")
  end
  local fc_out = run_cmd("fc-list", { "-f", "%{family}\n" }, { capture = true }).stdout
  local installed = {}
  for line in (fc_out:gsub(",", "\n") .. "\n"):gmatch("(.-)\n") do
    installed[trim(line):lower()] = true
  end
  if not installed[family:lower()] then
    error(string.format("font '%s' is not installed", family))
  end

  local paths = {
    CONFIG .. "/alacritty/alacritty.toml",
    CONFIG .. "/kitty/kitty.conf",
    CONFIG .. "/ghostty/config",
    CONFIG .. "/fontconfig/conf.d/99-tamlinux-monospace.conf",
    CONFIG .. "/fontconfig/fonts.conf",
  }
  local quoted = json.encode(family)

  with_transaction("font", paths, nil, function()
    for i = 1, 3 do
      local path = paths[i]
      if P.exists(path) then
        local text = assert(P.read_file(path))
        if suffix_of(path) == ".toml" then
          -- Replace family = "..." (handling escaped quotes inside string)
          local out = {}
          for line in (text .. "\n"):gmatch("(.-)\n") do
            local new_line = line:gsub('(%f[%w_]family%s*=%s*)"', function(prefix)
              return prefix .. "\0"
            end)
            if new_line:find("\0", 1, true) then
              -- Careful scan past quoted string with escapes
              local res = {}
              local p = 1
              while true do
                local z = new_line:find("\0", p, true)
                if not z then
                  res[#res + 1] = new_line:sub(p)
                  break
                end
                res[#res + 1] = new_line:sub(p, z - 1)
                local q = z + 1
                while q <= #new_line do
                  local ch = new_line:sub(q, q)
                  if ch == "\\" then q = q + 2
                  elseif ch == '"' then q = q + 1; break
                  else q = q + 1 end
                end
                res[#res + 1] = quoted
                p = q
              end
              new_line = table.concat(res)
            end
            out[#out + 1] = new_line
          end
          text = table.concat(out, "\n")
          if not text:sub(-1) == "\n" then text = text:sub(1, -2) end
          -- Preserve exact trailing newline behavior
          local orig_nl = (assert(P.read_file(path))):sub(-1) == "\n"
          if not orig_nl and text:sub(-1) == "\n" then text = text:sub(1, -2) end
        elseif P.basename(path) == "kitty.conf" then
          local n = 0
          local out = {}
          for line in (text .. "\n"):gmatch("(.-)\n") do
            if line:match("^%s*font_family%s+") then
              out[#out + 1] = "font_family " .. family
              n = n + 1
            else
              out[#out + 1] = line
            end
          end
          local orig_nl = text:sub(-1) == "\n"
          text = table.concat(out, "\n")
          if not orig_nl and text:sub(-1) == "\n" then text = text:sub(1, -2) end
          if n == 0 then text = text .. "\nfont_family " .. family .. "\n" end
        else
          local n = 0
          local out = {}
          for line in (text .. "\n"):gmatch("(.-)\n") do
            if line:match("^%s*font%-family%s*=") then
              out[#out + 1] = "font-family = " .. quoted
              n = n + 1
            else
              out[#out + 1] = line
            end
          end
          local orig_nl = text:sub(-1) == "\n"
          text = table.concat(out, "\n")
          if not orig_nl and text:sub(-1) == "\n" then text = text:sub(1, -2) end
          if n == 0 then text = text .. "\nfont-family = " .. quoted .. "\n" end
        end
        atomic(path, text)
      end
    end

    atomic(paths[4],
      '<?xml version="1.0"?>\n<fontconfig><match target="pattern"><test name="family" qual="any"><string>monospace</string></test><edit name="family" mode="prepend_first" binding="strong"><string>'
      .. xml_escape(family) .. '</string></edit></match></fontconfig>\n')

    local tree
    if P.exists(paths[5]) then
      tree = xml_parse(assert(P.read_file(paths[5])))
      if tree.kind ~= "elem" or tree.tag ~= "fontconfig" then
        error("expected fontconfig root")
      end
    else
      tree = {
        kind = "elem", tag = "fontconfig", attrs = {}, attr_order = {},
        children = {
          {
            kind = "elem", tag = "include",
            attrs = { ignore_missing = "yes" }, attr_order = { "ignore_missing" },
            children = { { kind = "text", text = "conf.d" } },
          },
        },
      }
    end

    local kept = {}
    for _, node in ipairs(tree.children) do
      local drop = false
      if node.kind == "elem" and node.tag == "include" and elem_text(node) == "conf.d/99-tamlinux-monospace.conf" then
        drop = true
      elseif node.kind == "elem" and node.tag == "match" and (node.attrs.target or "pattern") == "pattern" then
        for _, t in ipairs(node.children) do
          if t.kind == "elem" and t.tag == "test" and t.attrs.name == "family" then
            for _, s in ipairs(t.children) do
              if s.kind == "elem" and s.tag == "string" and trim(elem_text(s)) == "monospace" then
                drop = true
                break
              end
            end
          end
          if drop then break end
        end
      end
      if not drop then kept[#kept + 1] = node end
    end
    kept[#kept + 1] = {
      kind = "elem", tag = "include",
      attrs = { ignore_missing = "yes" }, attr_order = { "ignore_missing" },
      children = { { kind = "text", text = "conf.d/99-tamlinux-monospace.conf" } },
    }
    tree.children = kept
    atomic(paths[5], '<?xml version="1.0"?>\n' .. xml_serialize(tree) .. "\n")
  end)

  run_cmd("tam-restart-terminal", {}, { check = false })
  run_cmd("tam-restart-shell", {}, { check = false })
  run_cmd("tam-hook", { "font-set", family })
end

local function branding(target, operation, image)
  local destination = CONFIG .. "/tamlinux/branding/" .. target .. ".txt"
  with_transaction("branding-" .. target, { destination }, nil, function()
    if operation == "reset" then
      atomic(destination, assert(P.read_file(ASSETS .. "/branding/" .. target .. ".txt")))
    elseif operation == "text" then
      if not P.exists(destination) then
        atomic(destination, assert(P.read_file(ASSETS .. "/branding/" .. target .. ".txt")))
      end
      run_cmd("tam-launch-editor", { destination })
    elseif operation == "image" then
      if image == nil then
        image = trim(run_cmd("tam-file-select", { "--title", "Pick PNG or SVG", "--extensions", "png svg" }, { capture = true }).stdout)
      end
      if not image or image == "" then return end
      run_cmd("tam-transcode-ascii", { image, destination, "--width", "54", "--height", "26" })
    else
      error("expected text, image or reset")
    end
  end)
  run_cmd("tam-launch-about", {}, { check = false })
end

local function title_case(s)
  return (s:gsub("-", " "):gsub("(%a)([%w_']*)", function(a, b) return a:upper() .. b:lower() end))
end

local function main(argv)
  if #argv < 1 then error("missing action") end
  local action = argv[1]
  local args = {}
  for i = 2, #argv do args[#args + 1] = argv[i] end

  ffi.C.umask(tonumber("077", 8))
  assert(P.makedirs(CURRENT))

  local mutating_set = {
    initialize = true, set = true, refresh = true,
    remove = true, install = true,
    ["font-set"] = true, ["branding-about"] = true,
  }
  local lock_fd = nil
  if mutating_set[action] then
    lock_fd = ffi.C.open(CURRENT .. "/.theme.lock", bit.bor(P.O_WRONLY, P.O_CREAT, 0x400), ffi.cast("unsigned int", tonumber("600", 8)))
    if lock_fd < 0 then error("cannot open theme lock: " .. P.strerror()) end
    ffi.C.flock(lock_fd, LOCK_EX)
  end

  local ok, err = pcall(function()
    if action == "initialize" and (#args == 0 or (#args == 1 and args[1] == "--sync")) then
      if #args == 1 and args[1] == "--sync" then
        sync_state()
      elseif not (P.exists(CURRENT .. "/theme") or P.is_link(CURRENT .. "/theme")
        or P.exists(CURRENT .. "/theme.name") or P.is_link(CURRENT .. "/theme.name")) then
        set_theme("tokyo-night", false, false)
      elseif not P.lexists(CURRENT .. "/theme") and P.is_file(CURRENT .. "/theme.name") then
        sync_state()
      else
        local active = CURRENT .. "/theme"
        if P.is_link(active) and P.is_dir(active) then
          local source = resolve_path(active, false)
          if is_relative_to(source, resolve_path(STATE .. "/theme-generations", false)) then
            with_transaction("theme-directory-migration", { active }, nil, function()
              publish_theme_directory(source, active)
            end)
          end
        end
      end
    elseif action == "journal" and #args == 0 then
      io.stdout:write(Journal.new("theme-application", application_paths()).directory .. "\n")
    elseif action == "set" and #args == 1 then
      set_theme(args[1])
    elseif action == "refresh" and #args == 0 then
      set_theme(selected(), true)
    elseif action == "current" and #args == 0 then
      io.stdout:write(title_case(selected()) .. "\n")
    elseif action == "list" and #args == 0 then
      local out = {}
      for _, t in ipairs(themes()) do out[#out + 1] = title_case(t) end
      io.stdout:write(table.concat(out, "\n") .. "\n")
    elseif action == "remove" and #args <= 1 then
      local user_themes = CONFIG .. "/tamlinux/themes"
      if #args == 0 and not P.is_dir(user_themes) then
        error("no extra themes installed")
      end
      local chosen
      if #args == 1 then
        chosen = args[1]
      else
        local dirs = {}
        for _, entry in ipairs(P.listdir(user_themes) or {}) do
          if P.is_dir(user_themes .. "/" .. entry) then dirs[#dirs + 1] = entry end
        end
        local prompt_args = { "Remove extra theme" }
        for _, d in ipairs(dirs) do prompt_args[#prompt_args + 1] = d end
        chosen = trim(run_cmd("tam-menu-select", prompt_args, { capture = true }).stdout)
      end
      local theme = valid_name(chosen)
      local path = user_themes .. "/" .. theme
      if not P.exists(path) then error("no user theme by that name") end
      if theme == selected() then
        local fallback = "tokyo-night"
        if theme == "tokyo-night" then
          fallback = nil
          for _, t in ipairs(themes()) do
            if t ~= theme then fallback = t; break end
          end
          if not fallback then error("no other theme available") end
        end
        set_theme(fallback)
      end
      Journal.new("theme-remove", { path })
      remove_path(path)
    elseif action == "install" and #args <= 1 then
      install_theme(args[1] or "")
    elseif action == "font-set" and #args == 1 then
      font_set(args[1])
    elseif action == "branding-about" and (#args == 1 or #args == 2) then
      branding("about", args[1], args[2])
    else
      error("invalid arguments for tam-theme-" .. tostring(action))
    end
  end)

  if lock_fd ~= nil then
    ffi.C.flock(lock_fd, LOCK_UN)
    ffi.C.close(lock_fd)
  end

  if not ok then
    local msg = tostring(err):gsub("^[^:]+:%d+:%s*", "")
    io.stderr:write("tamlinux theme: " .. msg .. "\n")
    os.exit(1)
  end
end

M.prepare_gtk4_pair = prepare_gtk4_pair
M.sync_shell = sync_shell
M.set_theme = set_theme
M.tamarack_colors = tamarack_colors
M.gtk_read = gtk_read
M.with_transaction = with_transaction
M.publish_theme_directory = publish_theme_directory
M.Journal = Journal

if (... == "__tam_theme_engine_module__") then
  return M
end

main(arg)
