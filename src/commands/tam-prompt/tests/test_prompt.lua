package.path = "../../../tests/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P = C.T, C.P
local S = T.suite("Prompt helper")

local function run_prompt(args, tty_input, stdin_text)
    local result
    T.with_tempdir(function(root)
        local tty = root .. "/tty_in"
        local out = root .. "/tty_out"
        P.write(tty, tty_input or "")
        P.write(out, "")
        local env = {
            PATH = os.getenv("PATH"),
            TAM_PROMPT_TTY = tty,
            TAM_PROMPT_OUT = out,
        }
        result = P.run({ "/usr/bin/bash", "./tam-prompt", table.unpack(args) },
            { env = env, clear_env = true, stdin = stdin_text or "", timeout = 5 })
        result.tty_out = P.read(out)
    end)
    return result
end

S.test("confirm accepts yes and rejects no or empty", function()
    T.eq(run_prompt({ "confirm", "Proceed?" }, "y\n").code, 0)
    T.eq(run_prompt({ "confirm", "Proceed?" }, "YES\n").code, 0)
    T.eq(run_prompt({ "confirm", "Proceed?" }, "n\n").code, 1)
    T.eq(run_prompt({ "confirm", "Proceed?" }, "\n").code, 1)
end)

S.test("input reads text with prompt, header, and placeholder", function()
    local r = run_prompt({ "input", "--header", "Repo", "--prompt", "URL> ", "--placeholder=https://example.com" },
        "https://tamlinux.org\n")
    T.eq(r.code, 0, r.stderr)
    T.eq(r.stdout, "https://tamlinux.org\n")
    T.contains(r.tty_out, "Repo")
    T.contains(r.tty_out, "URL> ")
end)

S.test("choose selects by number from positional args even with trailing --header", function()
    local r = run_prompt({ "choose", "Grab key from GitHub", "Paste key manually", "--header", "Method" }, "2\n")
    T.eq(r.code, 0, r.stderr)
    T.eq(r.stdout, "Paste key manually\n")
    T.contains(r.tty_out, "Method")
end)

S.test("choose reads items from stdin and defaults to first item on Enter", function()
    local r = run_prompt({ "choose", "--header", "Select drive" }, "\n", "/dev/sda\n/dev/nvme0n1\n")
    T.eq(r.code, 0, r.stderr)
    T.eq(r.stdout, "/dev/sda\n")
end)

return S
