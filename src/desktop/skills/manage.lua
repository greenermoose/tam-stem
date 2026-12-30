#!/usr/bin/env lua5.5
-- Register and verify the two delivered agent skills; preserve personal entries.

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
  ffi.cdef[[ char *realpath(const char *path, char *resolved_path); void free(void *ptr); ]]
  local r = src and ffi.C.realpath(src, nil) or nil
  local resolved = r ~= nil and ffi.string(r) or (src or "")
  if r ~= nil then ffi.C.free(r) end
  local dir = resolved:match("^(.*)/[^/]+$") or "."
  local home = os.getenv("HOME") or ""
  package.path = dir .. "/../lua/?.lua;" .. dir .. "/../../../../libtam/lua/?.lua;"
    .. (home ~= "" and (home .. "/.local/share/tamlinux/lua/?.lua;") or "")
    .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
end

local json = require("tam.json")
local P = require("tam.posix")

local SKILLS = { "tamlinux", "diagnose-crash" }
local DIRECTORIES = {
  ".agents/skills", ".claude/skills", ".codex/skills",
  ".pi/agent/skills", ".hermes/skills",
}
local DIR_SET = {}
for _, d in ipairs(DIRECTORIES) do DIR_SET[d] = true end
local INHERITED = "/usr/share/omarchy"

local M = {
  SKILLS = SKILLS,
  DIRECTORIES = DIRECTORIES,
}

local function rand_hex(nbytes)
  local f = assert(io.open("/dev/urandom", "rb"))
  local bytes = f:read(nbytes or 16)
  f:close()
  local out = {}
  for i = 1, #bytes do out[i] = string.format("%02x", bytes:byte(i)) end
  return table.concat(out)
end

local function normpath(p)
  local is_abs = p:sub(1, 1) == "/"
  local parts = {}
  for seg in p:gmatch("[^/]+") do
    if seg == ".." then
      if #parts > 0 and parts[#parts] ~= ".." then parts[#parts] = nil
      elseif not is_abs then parts[#parts + 1] = ".." end
    elseif seg ~= "." then
      parts[#parts + 1] = seg
    end
  end
  local joined = table.concat(parts, "/")
  if is_abs then return "/" .. joined end
  return joined ~= "" and joined or "."
end

local function abspath(p)
  if p:sub(1, 1) == "/" then return normpath(p) end
  return normpath(P.getcwd() .. "/" .. p)
end

local function resolves(path)
  -- Follow symlinks with loop detection, returning normalized target even if dangling
  -- (matches Python Path.resolve() which raises RuntimeError on loop -> nil here).
  local seen = {}
  local cur = abspath(path)
  local hops = 0
  while true do
    local r = ffi.C.realpath(cur, nil)
    if r ~= nil then
      local s = ffi.string(r)
      ffi.C.free(r)
      return s
    end
    -- Walk components from left to right to resolve intermediate symlinks and detect loops
    local parts = {}
    for seg in cur:gmatch("[^/]+") do parts[#parts + 1] = seg end
    local acc = ""
    local redirected = false
    for idx, seg in ipairs(parts) do
      local nxt = acc .. "/" .. seg
      local st = P.lstat(nxt)
      if st and st.is_link then
        if seen[nxt] then return nil end
        seen[nxt] = true
        hops = hops + 1
        if hops > 40 then return nil end
        local target = P.readlink(nxt)
        if not target then return nil end
        local rest = {}
        for j = idx + 1, #parts do rest[#rest + 1] = parts[j] end
        local combined = (target:sub(1, 1) == "/") and target or ((acc == "" and "/" or acc) .. "/" .. target)
        if #rest > 0 then combined = combined .. "/" .. table.concat(rest, "/") end
        cur = normpath(combined)
        redirected = true
        break
      end
      acc = nxt
    end
    if not redirected then return cur end
  end
end

local function is_relative_to(path, base)
  local b = base:gsub("/+$", "")
  local p = path:gsub("/+$", "")
  if p == b then return true end
  return p:sub(1, #b + 1) == b .. "/"
end

local function inherited(path)
  if not P.is_link(path) then return false end
  local target = resolves(path)
  return target ~= nil and is_relative_to(target, INHERITED)
end

local function owned(path, target)
  if not P.is_link(path) then return false end
  local raw = P.readlink(path)
  if not raw then return false end
  local full = (raw:sub(1, 1) == "/") and normpath(raw) or normpath(P.dirname(path) .. "/" .. raw)
  return full == normpath(target)
end

function M.inspect(home, data_home, store)
  local issues = json.array({})
  local root = data_home .. "/tamlinux/skills"
  local expected = resolves(store)
  if resolves(root) ~= expected then
    issues[#issues + 1] = "Skill data root does not match the selected package: " .. root
  end
  for _, name in ipairs(SKILLS) do
    local md = root .. "/" .. name .. "/SKILL.md"
    if not P.is_file(md) then
      issues[#issues + 1] = "Missing delivered skill: " .. md
    end
  end
  for _, rel in ipairs(DIRECTORIES) do
    local directory = home .. "/" .. rel
    if not P.is_dir(directory) then
      issues[#issues + 1] = "Missing agent skill directory: " .. directory
    else
      for _, entry_name in ipairs(P.listdir(directory) or {}) do
        local entry = directory .. "/" .. entry_name
        if entry_name == "omarchy" or inherited(entry) then
          issues[#issues + 1] = "Inherited agent skill: " .. entry
        end
      end
      for _, name in ipairs(SKILLS) do
        local entry = directory .. "/" .. name
        if not P.is_file(entry .. "/SKILL.md") or resolves(entry) ~= (expected and (expected .. "/" .. name) or nil) then
          issues[#issues + 1] = "Agent skill does not match the selected package: " .. entry
        end
      end
    end
  end
  return issues
end

function M.install(home, data_home, managed)
  local root = data_home .. "/tamlinux/skills"
  for _, name in ipairs(SKILLS) do
    if not P.is_file(root .. "/" .. name .. "/SKILL.md") then
      error("Install the selected skill data first: " .. root .. "/" .. name)
    end
  end
  local managed_set = {}
  for _, rel in ipairs(managed) do managed_set[rel] = true end

  for _, rel in ipairs(DIRECTORIES) do
    local directory = home .. "/" .. rel
    local target = resolves(directory)
    if target ~= nil and is_relative_to(target, INHERITED) then
      error("Preserving inherited whole-directory link: " .. directory)
    end
    local om = directory .. "/omarchy"
    if P.lexists(om) and not inherited(om) then
      error("Preserving personal entry named omarchy: " .. om)
    end
  end

  local home_parent = P.dirname(home)
  for _, rel in ipairs(managed) do
    local directory = home .. "/" .. rel
    local cur = directory
    while cur ~= home_parent and cur ~= "/" and cur ~= "." do
      if P.lexists(cur) and not P.is_dir(cur) then
        error("Preserving non-directory agent path: " .. cur)
      end
      local nxt = P.dirname(cur)
      if nxt == cur then break end
      cur = nxt
    end
    for _, name in ipairs(SKILLS) do
      local entry = directory .. "/" .. name
      if P.lexists(entry) and not (inherited(entry) or owned(entry, root .. "/" .. name)) then
        error("Preserving personal skill entry: " .. entry)
      end
    end
  end

  for _, rel in ipairs(DIRECTORIES) do
    if not managed_set[rel] then
      for _, name in ipairs(SKILLS) do
        local entry = home .. "/" .. rel .. "/" .. name
        if not P.is_file(entry .. "/SKILL.md") or resolves(entry) ~= resolves(root .. "/" .. name) then
          error("Whole-directory manager must supply Tamlinux skill: " .. entry)
        end
      end
    end
  end

  for _, rel in ipairs(DIRECTORIES) do
    local directory = home .. "/" .. rel
    if P.is_dir(directory) then
      for _, entry_name in ipairs(P.listdir(directory) or {}) do
        local entry = directory .. "/" .. entry_name
        if inherited(entry) then
          assert(P.unlink(entry))
          io.stdout:write("Removed inherited skill link: " .. entry .. "\n")
        end
      end
    end
  end

  for _, rel in ipairs(managed) do
    local directory = home .. "/" .. rel
    assert(P.makedirs(directory))
    for _, name in ipairs(SKILLS) do
      local entry = directory .. "/" .. name
      local target = root .. "/" .. name
      if not owned(entry, target) then
        local temporary = directory .. "/.tamlinux-skill-" .. rand_hex(16)
        local ok, err = pcall(function()
          assert(P.symlink(target, temporary))
          assert(P.rename(temporary, entry))
        end)
        P.unlink(temporary)
        if not ok then error(err, 0) end
        io.stdout:write("Registered Tamlinux skill: " .. entry .. "\n")
      end
    end
  end
end

function M.uninstall(home, data_home, managed)
  for _, rel in ipairs(managed) do
    for _, name in ipairs(SKILLS) do
      local entry = home .. "/" .. rel .. "/" .. name
      if owned(entry, data_home .. "/tamlinux/skills/" .. name) then
        assert(P.unlink(entry))
        io.stdout:write("Removed Tamlinux skill registration: " .. entry .. "\n")
      end
    end
  end
end

local function main(argv)
  local mode = nil
  local home = os.getenv("HOME") or ""
  local data_home = nil
  local store = nil
  local managed = nil
  local i = 1
  while i <= #argv do
    local a = argv[i]
    if a == "--install" or a == "--check" or a == "--uninstall" then
      if mode then io.stderr:write("conflicting modes\n"); return 2 end
      mode = a:sub(3)
    elseif a == "--home" then i = i + 1; home = argv[i]
    elseif a == "--data-home" then i = i + 1; data_home = argv[i]
    elseif a == "--store" then i = i + 1; store = argv[i]
    elseif a == "--managed-directory" then
      managed = {}
      while i + 1 <= #argv and argv[i + 1]:sub(1, 2) ~= "--" do
        i = i + 1
        if not DIR_SET[argv[i]] then
          io.stderr:write("invalid managed directory: " .. tostring(argv[i]) .. "\n")
          return 2
        end
        managed[#managed + 1] = argv[i]
      end
    else
      io.stderr:write("unknown argument: " .. tostring(a) .. "\n")
      return 2
    end
    i = i + 1
  end
  if not mode or not store then
    io.stderr:write("missing required arguments\n")
    return 2
  end
  home = abspath(home)
  local data = abspath(data_home or os.getenv("XDG_DATA_HOME") or (home .. "/.local/share"))
  managed = managed or DIRECTORIES

  local ok, res = pcall(function()
    if mode == "install" then
      if resolves(data .. "/tamlinux/skills") ~= resolves(store) then
        error("Skill data root does not match the selected package")
      end
      M.install(home, data, managed)
    elseif mode == "uninstall" then
      M.uninstall(home, data, managed)
      return "uninstalled"
    end
    return M.inspect(home, data, store)
  end)
  if not ok then
    local msg = tostring(res):gsub("^[^:]+:%d+:%s*", "")
    io.stderr:write(msg .. "\n")
    return 1
  end
  if res == "uninstalled" then return 0 end
  io.stdout:write(json.encode({ ok = (#res == 0), issues = res }, { indent = 2 }) .. "\n")
  return (#res == 0) and 0 or 1
end

if (... == "__tam_agent_skills_module__") then
  return M
end

os.exit(main(arg))
