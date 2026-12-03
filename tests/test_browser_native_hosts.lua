--- Exercise real frame handling and side-effect boundaries.
local H = require("harness")
local P = require("pydriver")

local ROOT = H.ROOT
local NATIVE = ROOT .. "/src/desktop/browser"
local HOST = NATIVE .. "/native_host.py"

local T = H.suite("test_browser_native_hosts")

local PRE = ([==[
import importlib.util, json, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("native_host", "HOSTPATH")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
]==]):gsub("HOSTPATH", HOST)

local function frame(value)
  local data = H.json_encode(value)
  local n = #data
  local b1 = n % 256
  local b2 = math.floor(n / 256) % 256
  local b3 = math.floor(n / 65536) % 256
  local b4 = math.floor(n / 16777216) % 256
  return string.char(b1, b2, b3, b4) .. data
end

T("extension keys match only allowed origins and owned names", function()
  local out = P.eval((PRE .. [==[
import base64, hashlib
results = []
for directory, action, name in [("copy-url", "copy", "copy_url"), ("yt-dlp", "download", "ytdlp")]:
    manifest = json.loads((Path("NATIVEROOT") / "extensions" / directory / "manifest.json").read_text())
    digest = hashlib.sha256(base64.b64decode(manifest["key"])).hexdigest()[:32]
    identity = "".join(chr(ord("a") + int(x, 16)) for x in digest)
    worker = (Path("NATIVEROOT") / "extensions" / directory / manifest["background"]["service_worker"]).read_text()
    results.append({"origin": m.ORIGINS[action],
                    "expected": "chrome-extension://" + identity + "/",
                    "native": "nativeMessaging" in manifest["permissions"],
                    "worker_ok": ("org.tamlinux." + name) in worker,
                    "no_omarchy": "com.omarchy" not in worker})
emit(results)
]==]):gsub("NATIVEROOT", NATIVE), { cwd = ROOT })
  for _, r in ipairs(out) do
    H.eq(r.origin, r.expected)
    H.eq(r.native, true)
    H.eq(r.worker_ok, true)
    H.eq(r.no_omarchy, true)
  end
end)

T("valid frame is read without shell interpretation", function()
  local url = 'https://example.org/a?x=$(id)&q="'
  local out = P.eval((PRE .. [==[
import sys, tempfile
url = json.loads(sys.stdin.read())
data = json.dumps({"url": url}).encode()
with tempfile.TemporaryFile() as stream:
    stream.write(len(data).to_bytes(4, "little") + data)
    stream.seek(0)
    got = m.request(stream)
emit({"got": got})
]==]), { input = H.json_encode(url), cwd = ROOT })
  H.eq(out.got, url)
end)

T("truncated oversized and invalid frames do not call tools", function()
  local maxmsg = P.eval((PRE .. [==[
emit({"max": m.MAX_MESSAGE})
]==]), { cwd = ROOT }).max
  local function lenprefix(n)
    return string.char(n % 256, math.floor(n / 256) % 256,
      math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256)
  end
  local cases = {
    "", string.char(5, 0, 0, 0) .. "{}",
    lenprefix(maxmsg + 1),
    frame({ url = "bad\ncommand" }),
    frame({ url = 12 }),
    frame({ url = "a", extra = true }),
  }
  local origin = P.eval((PRE .. [==[
emit({"origin": m.ORIGINS["copy"]})
]==]), { cwd = ROOT }).origin
  for i, data in ipairs(cases) do
    local r = H.run({ "python3", "-I", HOST, "copy", origin },
      { input = data, timeout = 10 })
    H.eq(r.code, 0, "case " .. i .. ": " .. r.err)
    local n = r.out:byte(1) + r.out:byte(2) * 256
      + r.out:byte(3) * 65536 + r.out:byte(4) * 16777216
    H.eq(n, #r.out - 4, "case " .. i)
    H.eq(H.json_decode(r.out:sub(5)), { copied = false }, "case " .. i)
  end
end)

T("wrong origin is refused before reading stdin", function()
  local origins = P.eval((PRE .. [==[
emit({"copy": m.ORIGINS["copy"], "download": m.ORIGINS["download"]})
]==]), { cwd = ROOT })
  local r = H.run({ "python3", "-I", HOST, "download", origins.copy },
    { input = frame({ url = "https://example.org" }), timeout = 5 })
  H.ne(r.code, 0)
  H.eq(r.out, "")
end)

T("copy passes url as stdin and stdout stays private", function()
  local out = P.eval((PRE .. [==[
calls = []
class FakeCompleted:
    def __init__(self): self.returncode = 0
real_run = m.subprocess.run
def fake_run(argv, **kwargs):
    calls.append({"argv": argv, "input": kwargs.get("input")})
    return FakeCompleted()
m.subprocess.run = fake_run
try:
    result = m.handle("copy", "a;$(id)")
finally:
    m.subprocess.run = real_run
emit({"result": result, "calls": [{"argv": c["argv"],
      "input": c["input"].decode() if isinstance(c["input"], bytes) else c["input"]}
      for c in calls]})
]==]), { cwd = ROOT })
  H.eq(out.result, { copied = true })
  H.eq(out.calls[1].argv, { "tam-copy", "--type", "text/plain" })
  H.eq(out.calls[1].input, "a;$(id)")
end)

T("download rejects non web urls and credentials before spawn", function()
  local out = P.eval((PRE .. [==[
from unittest.mock import patch
errors = []
with patch.object(m.subprocess, "Popen") as spawn:
    for url in ["file:///etc/passwd", "--exec=id",
                "https://user:secret@example.org", "http:///empty"]:
        try:
            m.handle("download", url)
            errors.append(None)
        except ValueError:
            errors.append("ValueError")
    emit({"errors": errors, "spawned": spawn.called})
]==]), { cwd = ROOT })
  H.eq(out.errors, { "ValueError", "ValueError", "ValueError", "ValueError" })
  H.eq(out.spawned, false)
end)

T("download detaches with one url argument and no browser pipe", function()
  local out = P.eval((PRE .. [==[
from unittest.mock import patch
with patch.object(m.subprocess, "Popen") as spawn:
    result = m.handle("download", "https://example.org/video")
    call = spawn.call_args
    emit({"result": result,
          "tail": call.args[0][-2:],
          "new_session": call.kwargs.get("start_new_session"),
          "stdout": call.kwargs.get("stdout")})
]==]), { cwd = ROOT })
  H.eq(out.result, { accepted = true })
  H.eq(out.tail, { "--download", "https://example.org/video" })
  H.eq(out.new_session, true)
  H.eq(out.stdout, -3)
end)
