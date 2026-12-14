#!/usr/bin/env luajit
-- Opt-in theme recovery proof worker: runs inside dbus-run-session with a
-- private D-Bus and dconf profile. Paths come from the environment.

local ffi = require("ffi")

local ENGINE_PATH = assert(os.getenv("TAMLINUX_THEME_ENGINE_PATH"))
local ADAPTER = assert(os.getenv("TAM_THEME_ADAPTER"))

local eng_dir = ENGINE_PATH:match("^(.*)/[^/]+$") or "."
local home = os.getenv("HOME") or ""
package.path = eng_dir .. "/../lua/?.lua;" .. eng_dir .. "/../../../../libtam/lua/?.lua;"
  .. (home ~= "" and (home .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local json = require("tam.json")
local P = require("tam.posix")

local function load_engine()
  local src = assert(P.read_file(ENGINE_PATH))
  src = src:gsub("^#![^\n]*\n", "\n")
  local chunk, err = loadstring(src, "@" .. ENGINE_PATH)
  assert(chunk, err)
  return chunk("__tam_theme_engine_module__")
end

local engine = load_engine()

local function which(cmd)
  for dir in (os.getenv("PATH") or "/usr/bin:/bin"):gmatch("[^:]+") do
    local p = dir .. "/" .. cmd
    if P.is_file(p) then return p end
  end
  error("missing command: " .. cmd)
end

local dconf = which("dconf")
local prefix = "/org/gnome/desktop/interface/"
local before = {
  [prefix .. "color-scheme"] = json.null,
  [prefix .. "gtk-theme"] = "'Personal'",
  [prefix .. "icon-theme"] = json.null,
}

local r = P.run({ "dconf", "write", prefix .. "gtk-theme", "'Personal'" })
assert(r and r.code == 0, "dconf write failed")
assert(P.is_file(os.getenv("XDG_CONFIG_HOME") .. "/dconf/tamlinux_proof"))

local function gtk_eq(a, b)
  for k, v in pairs(b) do
    if a[k] ~= v then return false end
  end
  return true
end

assert(gtk_eq(engine.gtk_read(dconf), before))

local settings = os.getenv("XDG_CONFIG_HOME") .. "/sample.conf"
assert(P.write_file(settings, "original\n"))

local observed, journal_dir
local ok, err = pcall(function()
  engine.with_transaction("real-dconf-proof", { settings }, dconf, function(journal)
    journal_dir = journal.directory
    local ar = P.run({ ADAPTER })
    assert(ar and ar.code == 0, "adapter failed")
    observed = engine.gtk_read(dconf)
    assert(observed[prefix .. "color-scheme"] == "'prefer-dark'")
    assert(observed[prefix .. "gtk-theme"] == "'Adwaita-dark'")
    assert(observed[prefix .. "icon-theme"] == "'Yaru-blue'")
    assert(P.write_file(settings, "later edit\n"))
    error("injected later failure")
  end)
end)
assert(not ok and tostring(err):find("injected later failure", 1, true), tostring(err))
assert(gtk_eq(engine.gtk_read(dconf), before))
assert(P.read_file(settings) == "original\n")

local record = assert(json.decode(assert(P.read_file(journal_dir .. "/manifest.json"))))
assert(record.status == "restored-after-failure")
assert(gtk_eq(record.gtkBefore, before))
assert(gtk_eq(record.gtkAfterFailure, observed))
assert(P.read_file(journal_dir .. "/" .. record.files[1].afterFailure.saved) == "later edit\n")
io.stdout:write("isolated dconf and file recovery passed\n")
