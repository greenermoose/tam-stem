--- Compile the production emission sink; no compositor, DRM or journal access.
local H = require("harness")

local ROOT = H.ROOT
local HEADER = ROOT .. "/src/desktop/native/providers/display/DisplayLog.hpp"

H.skip_unless(H.which("c++"), "C++ compiler required")

local T = H.suite("test_native_display_logging")

T("clocks severity bounds and file visibility", function()
  local dir = H.tmpdir("display-log")
  local source = dir .. "/probe.cpp"
  H.write(source, [==[
#include "DisplayLog.hpp"
#include <filesystem>
#include <thread>
#include <chrono>
int main(int argc, char** argv) {
    Tamlinux::CDisplayLog log;
    if (!log.open(argv[1])) return 1;
    log.write("hyprland", 7, "hidden-debug");
    log.write("aquamarine", 7, "hidden-backend-debug");
    if (!log.write("hyprland", 3, "ordinary-error")) return 2;
    if (!std::filesystem::file_size(argv[1])) return 3;
    std::this_thread::sleep_for(std::chrono::milliseconds(20));
    log.write("aquamarine", 3, "backend-error output=TEST crtc=0");
    log.write("aquamarine", 6, "connector-transition output=TEST", true);
    log.write("hyprland", 4, "one\ntwo\rthree\tend");
    log.write("hyprland", 4, std::string(8000, 'x'));
    return 0;
}
]==])
  local binary = dir .. "/probe"
  local header_dir = HEADER:match("^(.*)/[^/]*$")
  local r = H.run({ "c++", "-std=c++23", "-pthread", "-I" .. header_dir, source,
    "-o", binary }, { timeout = 120 })
  H.eq(r.code, 0, r.err)
  local file = dir .. "/native.log"
  r = H.run({ binary, file }, { timeout = 60 })
  H.eq(r.code, 0, r.err)
  local stream = H.splitlines(r.out)
  local retained = H.splitlines(H.read(file))
  H.eq(#stream, 5)
  for i, line in ipairs(stream) do
    H.eq((line:gsub("^<%d>", "")), retained[i], "line " .. i)
  end
  for _, line in ipairs(stream) do H.ok(#line < 4096, "line too long") end
  H.not_contains(r.out, "hidden")
  local mono = {}
  for _, line in ipairs(stream) do
    local ns = line:match("monotonic_ns=(%d+)")
    H.not_nil(ns, line)
    mono[#mono + 1] = tonumber(ns)
  end
  for i = 2, #mono do H.greater_eq(mono[i], mono[i - 1]) end
  H.greater_eq(mono[2] - mono[1], 10000000)
  H.contains(retained[4], "one two three end")
  H.ok(retained[#retained]:sub(-11) == "[truncated]", retained[#retained])
  local target = dir .. "/protected.log"
  H.write(target, "untouched")
  local link = dir .. "/linked.log"
  H.symlink(target, link)
  r = H.run({ binary, link }, { timeout = 60 })
  H.eq(r.code, 1)
  H.eq(H.read(target), "untouched")
  for _, line in ipairs(retained) do
    H.match(line, "wall_ns=%d+ monotonic_ns=%d+ component=%w+ severity=%d pid=%d+", line)
  end
end)

T("native patch embeds the exact tested sink", function()
  local header_dir = HEADER:match("^(.*)/[^/]*$")
  local patch = H.read(header_dir .. "/hyprland-output-workspace-logging.patch")
  local marker = "+++ b/src/debug/log/DisplayLog.hpp\n"
  local s = patch:find(marker, 1, true)
  H.not_nil(s, "patch marker")
  local rest = patch:sub(s + #marker)
  local e = rest:find("--- ", 1, true)
  local embedded = e and rest:sub(1, e - 1) or rest
  local lines = H.splitlines(embedded)
  -- drop the first (index) line like the Python suite's [1:]
  local out = {}
  for i = 2, #lines do
    local line = lines[i]
    if line:sub(1, 1) == "+" then out[#out + 1] = line:sub(2) end
  end
  H.eq(table.concat(out, "\n") .. "\n", H.read(HEADER))
end)
