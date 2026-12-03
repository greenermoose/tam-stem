--- No QML or JavaScript file in the shell names an Omarchy command.
-- The scanner below is a faithful Lua port of the test-local scanner: the
-- subject under test is the shell tree itself.
local H = require("harness")

local ROOT = H.ROOT
local DESKTOP = ROOT .. "/src/desktop"
local SHELL = os.getenv("TAMLINUX_SHELL_DIR") or (DESKTOP .. "/shell")

local SCRATCH = os.getenv("TAMLINUX_TEST_SCRATCH")
if not SCRATCH then
  for _, agent in ipairs({ "agy", "opencode" }) do
    if ROOT:find("worktrees/" .. agent, 1, true) then
      local dir = os.getenv("HOME") .. "/Code/tamlinux/worktrees/" .. agent .. "/scratch"
      if H.isdir(dir) then SCRATCH = dir end
    end
  end
end

local SUFFIXES = { [".qml"] = true, [".js"] = true }
local REGEX_PUNCT = { [":"] = true, ["("] = true, ["="] = true, ["!"] = true, ["&"] = true,
  ["|"] = true, ["?"] = true, ["{"] = true, ["}"] = true, [";"] = true, ["+"] = true,
  ["-"] = true, ["*"] = true, ["%"] = true, ["<"] = true, [">"] = true, ["~"] = true,
  ["^"] = true, ["["] = true }
local REGEX_WORDS = { ["return"] = true, ["typeof"] = true, ["case"] = true }
local TOKEN_OK = {}
for c in ("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-"):gmatch(".") do
  TOKEN_OK[c] = true
end
local function token_end(c) return c:match("[A-Za-z0-9]") ~= nil end
local function lookbehind_ok(c)
  return c == nil or c:match("[A-Za-z0-9._%-]") == nil
end

local T = H.suite("test_no_omarchy_commands")

local function shell_files(shell)
  local files = {}
  for _, pat in ipairs({ "*.qml", "*.js" }) do
    for _, path in ipairs(H.find(shell, pat)) do
      files[#files + 1] = path
    end
  end
  table.sort(files)
  return files
end

local function regex_starts(text, index)
  local prev = index - 1
  while prev >= 1 and text:sub(prev, prev):match("[ \t\r\n]") do prev = prev - 1 end
  if prev < 1 then return true end
  local char = text:sub(prev, prev)
  if (char == "+" or char == "-") and prev > 1 and text:sub(prev - 1, prev - 1) == char then
    return false
  end
  if REGEX_PUNCT[char] then return true end
  if char:match("[A-Za-z0-9_$]") then
    local start = prev
    while start >= 1 and text:sub(start, start):match("[A-Za-z0-9_$]") do start = start - 1 end
    return REGEX_WORDS[text:sub(start + 1, prev)] or false
  end
  return false
end

-- (line, token) for every Omarchy command named in a string literal.
local function scan(text)
  local found = {}
  local i, line, n = 1, 1, #text
  while i <= n do
    local char = text:sub(i, i)
    if char == "\n" then
      line = line + 1; i = i + 1
    elseif char == "/" and text:sub(i, i + 1) == "//" then
      while i <= n and text:sub(i, i) ~= "\n" do i = i + 1 end
    elseif char == "/" and text:sub(i, i + 1) == "/*" then
      i = i + 2
      while i + 1 <= n and not (text:sub(i, i) == "*" and text:sub(i + 1, i + 1) == "/") do
        if text:sub(i, i) == "\n" then line = line + 1 end
        i = i + 1
      end
      i = math.min(i + 2, n + 1)
    elseif char == '"' or char == "'" or char == "`" then
      local quote = char
      local start_line = line
      i = i + 1
      local body = {}
      while i <= n do
        char = text:sub(i, i)
        if char == "\\" and i + 1 <= n then
          body[#body + 1] = char
          body[#body + 1] = text:sub(i + 1, i + 1)
          if text:sub(i + 1, i + 1) == "\n" then line = line + 1 end
          i = i + 2
        else
          if char == quote then
            i = i + 1
            break
          end
          if char == "\n" then
            if quote ~= "`" then break end
            line = line + 1
          end
          body[#body + 1] = char
          i = i + 1
        end
      end
      local blob = table.concat(body)
      local j = 1
      while true do
        local s, e = blob:find("omarchy-", j, true)
        if not s then break end
        -- preceding char in the body (or the opening quote)
        local prev_ok = (s == 1) or lookbehind_ok(blob:sub(s - 1, s - 1))
        if prev_ok then
          local k = e + 1
          while k <= #blob and TOKEN_OK[blob:sub(k, k)] do k = k + 1 end
          if k > e + 1 and token_end(blob:sub(k - 1, k - 1)) then
            local tok = blob:sub(s, k - 1)
            found[#found + 1] = { start_line + select(2, blob:sub(1, s - 1):gsub("\n", "")), tok }
          end
          j = k
        else
          j = e + 1
        end
      end
    elseif char == "/" and regex_starts(text, i) then
      i = i + 1
      local in_class = false
      while i <= n do
        char = text:sub(i, i)
        if char == "\\" and i + 1 <= n then
          if text:sub(i + 1, i + 1) == "\n" then line = line + 1 end
          i = i + 2
        else
          if char == "\n" then break end
          if char == "[" then in_class = true
          elseif char == "]" then in_class = false
          elseif char == "/" and not in_class then
            i = i + 1
            break
          end
          i = i + 1
        end
      end
    else
      i = i + 1
    end
  end
  return found
end

-- Sorted (path relative to shell, line, token).
local function find_commands(shell)
  local found = {}
  for _, path in ipairs(shell_files(shell)) do
    local rel = path:sub(#shell + 2)
    local text = H.read(path)
    for _, row in ipairs(scan(text)) do
      found[#found + 1] = { rel, row[1], row[2] }
    end
  end
  table.sort(found, function(a, b)
    if a[1] ~= b[1] then return a[1] < b[1] end
    if a[2] ~= b[2] then return a[2] < b[2] end
    return a[3] < b[3]
  end)
  return found
end

-- Split found pairs into new (not exempt) and stale (exempt but gone).
local function check(found, pending)
  local first_line = {}
  for _, row in ipairs(found) do
    local key = row[1] .. "\0" .. row[3]
    if first_line[key] == nil or row[2] < first_line[key] then
      first_line[key] = row[2]
    end
  end
  local new, stale = {}, {}
  for key, line in pairs(first_line) do
    local sep = key:find("\0", 1, true)
    local path, token = key:sub(1, sep - 1), key:sub(sep + 1)
    if not pending[key] then
      new[#new + 1] = path .. ":" .. line .. ": " .. token
    end
  end
  for key in pairs(pending) do
    if first_line[key] == nil then
      local sep = key:find("\0", 1, true)
      stale[#stale + 1] = key:sub(1, sep - 1) .. ": " .. key:sub(sep + 1)
    end
  end
  table.sort(new)
  table.sort(stale)
  return new, stale
end

local function scan_files(files)
  -- H.tmpdir honors TAMLINUX_TEST_SCRATCH, mirroring the Python suite.
  local tmp = H.tmpdir("omarchy-scan")
  for name, content in pairs(files) do
    local target = tmp .. "/" .. name
    H.mkdirp(target:match("^(.*)/[^/]*$"))
    H.write(target, content)
  end
  return find_commands(tmp)
end

T("s1 double quoted path", function()
  H.eq(scan_files({ ["a.qml"] = 'x: "/usr/bin/omarchy-agent"' }),
    { { "a.qml", 1, "omarchy-agent" } })
end)

T("s2 single quoted arguments", function()
  H.eq(scan_files({ ["a.js"] = "run('omarchy-agent --pick')" }),
    { { "a.js", 1, "omarchy-agent" } })
end)

T("s3 template literal", function()
  H.eq(scan_files({ ["a.js"] = "var t = `omarchy-tmpl ${x}`" }),
    { { "a.js", 1, "omarchy-tmpl" } })
end)

T("s4 line comments", function()
  H.eq(scan_files({ ["a.js"] = "// omarchy-one\nvar a = 1 // omarchy-two" }), {})
end)

T("s5 block comment", function()
  H.eq(scan_files({ ["a.qml"] = "/* omarchy-one\nomarchy-two */\nx: \"omarchy-three\"" }),
    { { "a.qml", 3, "omarchy-three" } })
end)

T("s6 comment markers inside string", function()
  H.eq(scan_files({ ["a.js"] = 'var u = "// omarchy-instring"' }),
    { { "a.js", 1, "omarchy-instring" } })
end)

T("s7 escape does not end string", function()
  H.eq(scan_files({ ["a.js"] = 'var e = "a\\"b"; var f = "omarchy-after"' }),
    { { "a.js", 1, "omarchy-after" } })
end)

T("s8 quote inside regular expression", function()
  H.eq(scan_files({ ["a.js"] = 'var q = s.replace(/"/g, "")' .. "\n" .. 'var r = "omarchy-afterregex"' }),
    { { "a.js", 2, "omarchy-afterregex" } })
end)

T("s9 single quote inside regular expression", function()
  H.eq(scan_files({ ["a.js"] = "var q = s.split(/'/) // omarchy-comment" .. "\n" .. "var ok = 1" }), {})
end)

T("s10 division is not a regular expression", function()
  H.eq(scan_files({ ["a.js"] = 'var w = a / b; var v = c / d; var s = "omarchy-div"' }),
    { { "a.js", 1, "omarchy-div" } })
end)

T("s10b division after increment or decrement", function()
  H.eq(scan_files({ ["a.js"] = 'var n = i++ / 2; var s = "omarchy-inc"\nvar m = j-- / 2; var t = "omarchy-dec"' }),
    { { "a.js", 1, "omarchy-inc" }, { "a.js", 2, "omarchy-dec" } })
end)

T("s11 regular expression after return", function()
  H.eq(scan_files({ ["a.js"] = 'return /"[/]"/.test(s) ? "omarchy-ret" : ""' }),
    { { "a.js", 1, "omarchy-ret" } })
end)

T("s12 inherited wire names are now forbidden", function()
  H.eq(scan_files({ ["a.js"] = 'var a = "omarchy-action"; var b = \'omarchy-glyph\'; '
    .. 'var c = "omarchy-exec-argv"' }),
    { { "a.js", 1, "omarchy-action" }, { "a.js", 1, "omarchy-exec-argv" }, { "a.js", 1, "omarchy-glyph" } })
end)

T("s13 lookalike wire names kept", function()
  H.eq(scan_files({ ["a.js"] = 'var a = "omarchy-exec-argv2"; var b = "omarchy-actions"' }),
    { { "a.js", 1, "omarchy-actions" }, { "a.js", 1, "omarchy-exec-argv2" } })
end)

T("s14 token boundaries", function()
  H.eq(scan_files({ ["a.js"] = 'var a = "org.omarchy-x"; var b = "my_omarchy-x"; '
    .. 'var c = "x-omarchy-x"; var d = "omarchy-"' }), {})
end)

T("s15 other file types skipped", function()
  H.eq(scan_files({ ["notes.txt"] = '"omarchy-text"', ["qmldir"] = '"omarchy-text"' }), {})
end)

T("s16 nested directories", function()
  H.eq(scan_files({ ["x/y/Deep.qml"] = 'x: "omarchy-deep"' }),
    { { "x/y/Deep.qml", 1, "omarchy-deep" } })
end)

T("p1 exempt found", function()
  local new, stale = check({ { "a.qml", 3, "omarchy-a" } }, { ["a.qml\0omarchy-a"] = true })
  H.eq(new, {})
  H.eq(stale, {})
end)

T("p2 extra found", function()
  local new, stale = check({ { "a.qml", 3, "omarchy-a" }, { "b.js", 7, "omarchy-b" } },
    { ["a.qml\0omarchy-a"] = true })
  H.eq(new, { "b.js:7: omarchy-b" })
  H.eq(stale, {})
end)

T("p3 stale exemption", function()
  local new, stale = check({}, { ["a.qml\0omarchy-a"] = true })
  H.eq(new, {})
  H.eq(stale, { "a.qml: omarchy-a" })
end)

T("p4 new and stale", function()
  local new, stale = check({ { "b.js", 2, "omarchy-a" } }, { ["a.qml\0omarchy-a"] = true })
  H.eq(new, { "b.js:2: omarchy-a" })
  H.eq(stale, { "a.qml: omarchy-a" })
end)

T("p5 one pair on several lines", function()
  local new, stale = check({ { "a.qml", 3, "omarchy-a" }, { "a.qml", 9, "omarchy-a" } },
    { ["a.qml\0omarchy-a"] = true })
  H.eq(new, {})
  H.eq(stale, {})
end)
