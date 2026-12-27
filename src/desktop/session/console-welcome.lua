-- Generate an agetty issue file for an explicitly selected assembly.
local usage = "usage: console-welcome.lua [--cultivar NAME] [--version VERSION]\n"

local function fail(message)
    io.stderr:write(usage, "console-welcome.lua: ", message, "\n")
    os.exit(2)
end

local values = {}
local i = 1
while i <= #arg do
    local name, value = arg[i]:match("^(%-%-[^=]+)=(.*)$")
    if not name then
        name = arg[i]
        if name == "--help" or name == "-h" then
            io.write(usage, "Generate an agetty issue file for an explicitly selected assembly.\n")
            return
        end
        i = i + 1
        value = arg[i]
    end
    if name ~= "--cultivar" and name ~= "--version" then
        fail("unrecognized argument " .. name)
    end
    if value == nil or value:sub(1, 2) == "--" then
        fail(name .. " expects a value")
    end
    values[name] = value
    i = i + 1
end

local cultivar, version = values["--cultivar"], values["--version"]
if cultivar and not version then
    fail("a cultivar needs the version of its assembly")
end
for _, value in pairs(values) do
    if #value > 80 or not value:match("^[A-Za-z0-9][A-Za-z0-9 ._%-]*$") then
        fail("identity must be short, printable ASCII without escapes")
    end
end

local greeting = version and ("Welcome to Tamlinux " .. version .. "!") or "Welcome to Tamlinux!"
-- The color codes are raw escapes because BusyBox getty has no \e{...} names.
-- Color 3 is brown in the kernel's palette and gold in the Tamlinux palette.
local green, brown, reset = "\27[32m", "\27[33m", "\27[0m"
io.write("\n", green, [[
       /\\
      /\\/\\
     ///\\\\\\]], reset, "       ", greeting, "\n       ", brown, "||", reset, "\n\n")
if cultivar then
    io.write("     Cultivar:  ", cultivar, "\n")
end
io.write([[
     Rootstock: \S{PRETTY_NAME}
     Build:     \S{BUILD_ID}
     Kernel:    \r
     Console:   \l

     Log in with your user name and password.

]])
