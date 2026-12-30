--- Per-user bash defaults and keyserver list: once, preserving, removable.
local H = require("harness")

local ROOT = H.ROOT
local DESKTOP = ROOT .. "/src/desktop"
local BASE = DESKTOP .. "/user-defaults"
local APPLY = BASE .. "/apply"
-- The skeleton a fresh Arch account receives from the bash package.
local SKELETON = [===[
#
# ~/.bashrc
#

# If not running interactively, don't do anything
[[ $- != *i* ]] && return

alias ls='ls --color=auto'
alias grep='grep --color=auto'
PS1='[\u@\h \W]\$ '
]===]

local T = H.suite("test_user_defaults")

local S
local function setup()
  local home = H.tmpdir("tamlinux-user-defaults")
  S = { home = home, record = home .. "/.local/state/tamlinux/user-defaults",
    bashrc = home .. "/.bashrc", conf = home .. "/.gnupg/dirmngr.conf" }
  H.mkdirp(home .. "/.config/bash")
  H.symlink(BASE .. "/bash", home .. "/.config/bash/tamlinux")
end

local function run_apply(args, ok)
  local argv = { "/usr/bin/lua5.5", "-E", APPLY }
  for _, a in ipairs(args or {}) do argv[#argv + 1] = a end
  local r = H.run(argv, { env = { HOME = S.home, PATH = "/usr/bin" }, timeout = 60 })
  if ok == false then return r end
  H.eq(r.code, 0, r.err)
  return H.json_decode(r.out)
end

local function bash(args)
  local argv = { "/usr/bin/bash" }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  return H.run(argv, { env = { HOME = S.home, PATH = "/usr/bin", TERM = "dumb" },
    cwd = S.home, timeout = 30 })
end

T("skeleton bashrc gets blocks once and loads defaults", function()
  setup()
  H.write(S.bashrc, SKELETON)
  H.chmod("640", S.bashrc)
  H.eq(run_apply()["bashrc"], "blocks added")
  local text = H.read(S.bashrc)
  H.ok(text:sub(1, #"# >>> tamlinux env >>>\n") == "# >>> tamlinux env >>>\n", "env header")
  H.eq(text:gsub("%s+$", ""):sub(-#"# <<< tamlinux rc <<<"), "# <<< tamlinux rc <<<", "rc footer")
  H.contains(text, SKELETON)
  H.eq(H.stat_mode(S.bashrc), "640")
  local original = H.json_decode(H.read(S.record .. "/bashrc.original"))
  H.eq(original.kind, "file")
  H.eq(original.text, SKELETON)
  H.eq(H.stat_mode(S.record .. "/bashrc.original"), "600")
  H.eq(run_apply()["bashrc"], "already present")
  H.eq(H.read(S.bashrc), text)

  -- Non-interactive shells (SSH commands) pass the env block before the
  -- skeleton returns; interactive shells also load rc after the skeleton.
  local quiet = bash({ "-c", ". ~/.bashrc; printf %s \"$PATH\"" })
  -- First, so a program put there is used until it is removed.
  H.eq(quiet.out:match("^[^:]*"), S.home .. "/.local/bin")
  local interactive = bash({ "-i", "-c", 'printf \'%s|%s|%s\' "$EDITOR" "$HISTSIZE" "$(alias ..)"' })
  H.eq(interactive.code, 0, interactive.err)
  local hi = bash({ "-i", "-c", "alias hi" })
  H.eq(hi.code, 0, hi.err)
  H.contains(hi.out, "alias hi='tam hi'")
  local start = bash({ "-i", "-c", "alias start" })
  H.eq(start.code, 0, start.err)
  H.contains(start.out, "alias start='tam go'")
  local shortcuts = bash({ "-i", "-c", "alias hello; type -t go; help -s cd" })
  H.eq(shortcuts.code, 0, shortcuts.err)
  H.contains(shortcuts.out, "alias hello='tam hi'")
  H.contains(shortcuts.out, "function")
  H.contains(shortcuts.out, "cd:")
  local last = H.splitlines(interactive.out)
  H.eq(last[#last], "tam-launch-editor --inline|32768|alias ..='cd ..'")
end)

T("linked bashrc is left to its manager", function()
  setup()
  local managed = S.home .. "/managed-bashrc"
  H.write(managed, "# managed\n")
  H.symlink(managed, S.bashrc)
  H.eq(run_apply()["bashrc"], "managed elsewhere; unchanged")
  H.eq(H.readlink(S.bashrc), managed)
  H.eq(H.read(managed), "# managed\n")
  H.ok(not H.exists(S.record .. "/bashrc.original"))
end)

T("remove keeps later edits and refuses edited blocks", function()
  setup()
  H.write(S.bashrc, SKELETON)
  run_apply()
  local edited = H.read(S.bashrc):gsub("alias grep", "export LATER=1\nalias grep", 1)
  H.write(S.bashrc, edited)
  H.eq(run_apply({ "--remove" })["bashrc"], "blocks removed")
  H.eq(H.read(S.bashrc),
    SKELETON:gsub("alias grep", "export LATER=1\nalias grep", 1))
  H.eq(run_apply({ "--remove" })["bashrc"], "nothing to remove")

  run_apply()
  H.write(S.bashrc, H.read(S.bashrc):gsub("~/.config/bash/tamlinux/rc %]%]", "~/other ]]", 1))
  local before = H.read(S.bashrc)
  H.eq(run_apply({ "--remove" }, false).code, 2)
  H.eq(H.read(S.bashrc), before)
end)

T("absent bashrc is created and removal restores absence", function()
  setup()
  H.eq(run_apply()["bashrc"], "blocks added")
  H.ok(H.isfile(S.bashrc))
  run_apply({ "--remove" })
  H.ok(not H.exists(S.bashrc))
end)

T("dirmngr written once private and removed only unchanged", function()
  setup()
  H.eq(run_apply()["dirmngr"], "written")
  H.eq(H.read(S.conf), H.read(BASE .. "/gnupg/dirmngr.conf"))
  H.eq(H.stat_mode(S.conf), "600")
  H.eq(H.stat_mode(S.home .. "/.gnupg"), "700")
  H.eq(run_apply()["dirmngr"], "present; unchanged")
  os.remove(S.conf)
  H.eq(run_apply()["dirmngr"], "removed by user; not recreated")
  H.ok(not H.exists(S.conf))
end)

T("existing dirmngr is never replaced", function()
  setup()
  H.mkdirp(S.home .. "/.gnupg")
  H.chmod("700", S.home .. "/.gnupg")
  H.write(S.conf, "keyserver hkps://keys.openpgp.org\n")
  H.eq(run_apply()["dirmngr"], "present; unchanged")
  H.eq(H.read(S.conf), "keyserver hkps://keys.openpgp.org\n")
  H.eq(run_apply({ "--remove" })["dirmngr"], "nothing to remove")
  H.ok(H.exists(S.conf))
end)

T("removal keeps a changed dirmngr", function()
  setup()
  run_apply()
  H.write(S.conf, H.read(S.conf) .. "keyserver hkps://keys.openpgp.org\n")
  H.eq(run_apply({ "--remove" })["dirmngr"], "changed since written; kept")
  H.ok(H.exists(S.conf))
  run_apply() -- unchanged file: still not replaced
  H.contains(H.read(S.conf), "keys.openpgp.org")
end)

T("keyserver values and payload names", function()
  setup()
  local lines = {}
  for _, line in ipairs(H.splitlines(H.read(BASE .. "/gnupg/dirmngr.conf"))) do
    if line ~= "" then lines[#lines + 1] = line end
  end
  H.eq(lines, { "keyserver hkps://keyserver.ubuntu.com", "keyserver hkps://pgp.surfnet.nl",
    "keyserver hkps://keys.mailvelope.com", "keyserver hkps://keyring.debian.org",
    "keyserver hkps://pgp.mit.edu", "connect-quick-timeout 4" })
  for _, path in ipairs(H.find(BASE, "*")) do
    if H.isfile(path) then
      local name = path:match("([^/]*)$")
      if name ~= "LICENSE-bash" and name ~= "README" then
        local text = H.read(path):lower()
        for _, word in ipairs({ "omarchy", "omacom", "/home/" }) do
          H.not_contains(text, word, path)
        end
      end
    end
  end
  local function bash_files(dir)
    for _, name in ipairs(H.listdir(dir)) do
      local p = dir .. "/" .. name
      if H.isfile(p) and name ~= "inputrc" then
        H.eq(H.run({ "/usr/bin/bash", "-n", p }).code, 0, p)
      end
    end
  end
  bash_files(BASE .. "/bash")
  bash_files(BASE .. "/bash/fns")
end)
