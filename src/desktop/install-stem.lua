-- Install desktop data under one relocatable prefix.
local function quote(value)
    return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function command(...)
    local words = { ... }
    for i, word in ipairs(words) do words[i] = quote(word) end
    return table.concat(words, " ")
end

local function run(...)
    local line = command(...)
    assert(os.execute(line) == true, "command failed: " .. line)
end

local function capture(...)
    local line = command(...)
    local pipe = assert(io.popen(line .. [[ && printf "\001"]]))
    local output = assert(pipe:read("*a"))
    pipe:close()
    assert(output:sub(-1) == "\1", "command failed: " .. line)
    return output:sub(1, -2)
end

local function read(path)
    local file = assert(io.open(path, "rb"))
    local data = assert(file:read("*a"))
    assert(file:close())
    return data
end

local function write(path, data)
    local file = assert(io.open(path, "wb"))
    assert(file:write(data))
    assert(file:close())
end

local function trim(value)
    return value:match("^%s*(.-)%s*$")
end

local cultivars = {
    ["0.7"] = "Northern Torch", ["0.8"] = "Bear Swamp", ["0.9"] = "Newport Beauty",
    ["0.10"] = "Nash Pendula", ["1.0"] = "Craftsbury Flats", ["1.1"] = "Postus",
    ["1.2"] = "Deborah Waxman", ["1.3"] = "Stubby",
}

local function validate(version, cultivar)
    local minor = version:match("^(%d+%.%d+)$") or version:match("^(%d+%.%d+)%.")
    assert(minor, "invalid cultivar version format: " .. version)
    if cultivar == "Development" then return end
    local patch = version:match("^0%.7%.(%d+)$")
    assert(version:match("^%d+%.%d+%.%d+$") and not version:find("^0%d") and not version:find("%.0%d")
        and not version:match("^0%.[0-6]%.") and (not patch or tonumber(patch) >= 27),
        "unsupported cultivar version: " .. version)
    local expected = cultivars[minor]
    if expected then
        assert(cultivar == expected, ("cultivar %q does not match version %q (expected %q for %s)")
            :format(cultivar, version, expected, minor))
    else
        for other, name in pairs(cultivars) do
            assert(name ~= cultivar, ("cultivar %q belongs to %s, not %s (%q)")
                :format(cultivar, other, minor, version))
        end
    end
end

local function install(options)
    local prefix = options.prefix
    assert(prefix and prefix:sub(1, 1) == "/", "PREFIX must be absolute without . or .. components")
    for component in prefix:gmatch("[^/]+") do
        assert(component ~= "." and component ~= "..", "PREFIX must be absolute without . or .. components")
    end

    local script = capture("/usr/bin/realpath", "--", arg[0]):sub(1, -2)
    local source = assert(script:match("^(.*)/src/desktop/[^/]+$"))
    local version = trim(options["cultivar-version"] or os.getenv("CULTIVAR_VERSION") or "")
    local cultivar = trim(options["cultivar-name"] or os.getenv("CULTIVAR_NAME") or "")
    if cultivar == "" then cultivar = "Development" end
    if version ~= "" then validate(version, cultivar) end

    local destdir = options.destdir or ""
    local root = destdir .. prefix
    local data = root .. "/share/tamlinux"

    local function tree(src, dst)
        local target = root .. "/" .. dst
        run("/bin/mkdir", "-p", "--", target)
        local pack = command("/bin/tar", "--hard-dereference",
            "-C", source .. "/" .. src, "-cf", "-", ".")
        local unpack = command("/bin/tar", "--no-same-owner", "--same-permissions", "-C", target, "-xf", "-")
        run("/usr/bin/env", "-i", "/bin/bash", "--noprofile", "--norc", "-o", "pipefail", "-c", pack .. " | " .. unpack)
    end

    local function file(src, dst, mode)
        local target = root .. "/" .. dst
        run("/bin/mkdir", "-p", "--", assert(target:match("^(.*)/[^/]+$")))
        run("/usr/bin/install", "-m", mode or "0644", "--", source .. "/" .. src, target)
    end

    -- The graphical session, shell host, menus and plugins come from tam-twig (D303).
    -- session/ here holds the console entry and session-init helpers.
    for _, name in ipairs({ "session", "skills", "browser", "assets", "native" }) do
        tree("src/desktop/" .. name, "share/tamlinux/" .. name)
    end
    tree("src/share/nftables", "share/tamlinux/nftables")
    tree("src/share/console", "share/tamlinux/console")
    for _, name in ipairs({ "bash", "gnupg" }) do
        tree("src/desktop/user-defaults/" .. name, "share/tamlinux/user-defaults/" .. name)
    end
    for _, name in ipairs({ "user-defaults/apply", "user-defaults/LICENSE-bash", "README" }) do
        file("src/desktop/" .. name, "share/tamlinux/" .. name)
    end
    file("src/desktop/session/desktop", "bin/tam-desktop", "0755")

    -- Only the assembly supplies a Tamlinux version. A standalone component
    -- installation must leave any delivery metadata alone.
    if version ~= "" then
        write(data .. "/version", version .. "\n")
        write(data .. "/cultivar", cultivar .. "\n")
        write(data .. "/assets/version", version .. "\n")
    end
    -- Grow moves these two to /usr/share/fonts/tamlinux.
    for _, font in ipairs({ "TamlinuxIcons.ttf", "NotoEmoji-Regular.ttf" }) do
        file("src/desktop/assets/fonts/" .. font, "share/fonts/truetype/" .. font)
        assert(os.remove(data .. "/assets/fonts/" .. font))
    end
    assert(os.remove(data .. "/assets/fonts/source.ttf"))
    file("src/desktop/assets/LICENSE-omarchy", "share/tamlinux/assets/fonts/LICENSE")
    run("/usr/bin/find", data .. "/assets/themes", "-name", "vscode.json", "-delete")
    file("src/desktop/assets/icons/tamlinux-discord.png",
        "share/icons/hicolor/256x256/apps/tamlinux-discord.png")

    local tools = { '"englishData": "/usr/share/tessdata/eng.traineddata"' }
    for _, name in ipairs({ "ffmpeg", "ffprobe", "gpu-screen-recorder", "mpv",
            "tesseract", "v4l2-ctl", "wl-copy", "zbarimg" }) do
        tools[#tools + 1] = ('"%s": "/usr/bin/%s"'):format(name, name)
    end
    write(data .. "/capture-tools.json", "{" .. table.concat(tools, ", ") .. "}\n")
    write(data .. "/provider-tools.json",
        '{"asdcontrol": "/usr/lib/tamlinux/asdcontrol", "tensaku": "/usr/bin/tensaku"}\n')

    local welcome = source .. "/src/desktop/session/console-welcome.lua"
    local interpreter = os.getenv("LUA") or "/usr/bin/lua5.5"
    write(data .. "/console/welcome-generic.issue", capture(interpreter, "-E", welcome))
    if version ~= "" then
        write(data .. "/console/welcome.issue",
            capture(interpreter, "-E", welcome, "--version", version, "--cultivar", cultivar))
    end

    for _, scope in ipairs({ "user", "system" }) do
        local templates = source .. "/src/desktop/systemd/" .. scope
        if os.execute(command("/usr/bin/test", "-d", templates)) == true then
            local units = root .. "/share/systemd/" .. scope
            run("/bin/mkdir", "-p", "--", units)
            local listing = capture("/usr/bin/find", "-L", templates, "-maxdepth", "1", "-type", "f", "-print0")
            for path in listing:gmatch("([^%z]+)%z") do
                local name = path:match("[^/]+$")
                local unit = read(templates .. "/" .. name):gsub("@PREFIX@", function() return prefix end)
                write(units .. "/" .. name, unit)
            end
        end
    end
end

local function main()
    local options = {}
    local allowed = { prefix = true, destdir = true, ["cultivar-version"] = true, ["cultivar-name"] = true }
    local i = 1
    while i <= #arg do
        if arg[i] == "--help" or arg[i] == "-h" then
            io.write("usage: install-stem.lua --prefix PREFIX [--destdir DIR] ",
                "[--cultivar-version VERSION] [--cultivar-name NAME]\n")
            return
        end
        local name, value = arg[i]:match("^%-%-([^=]+)=(.*)$")
        if not name then
            name = arg[i]:match("^%-%-(.+)$")
            i = i + 1
            value = arg[i]
        end
        assert(allowed[name] and value ~= nil, "invalid argument " .. tostring(name))
        options[name] = value
        i = i + 1
    end
    install(options)
end

local ok, message = pcall(main)
if not ok then
    io.stderr:write("install-stem: ", tostring(message), "\n")
    os.exit(1)
end
