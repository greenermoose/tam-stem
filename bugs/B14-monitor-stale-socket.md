# B14: tam-monitor cannot start after its worker was killed

- **Status:** Fix available
- **Severity:** medium
- **Affected versions:** 0.3.36 and earlier
- **Fixed in:** 0.3.37
- **Reported:** 2026-12-29, found in review by Claude Code
- **Found by:** R1

## What happens

`tam-monitor keep` says "Cannot create monitor supervisor listener" on that
console until the file is deleted or the computer restarts. `blank
--monitor` without `--seconds` asks for options that blank does not have.

## What should happen

The next session starts.

## Steps to reproduce

Kill the recovery worker with SIGKILL during `keep --shell`, then run
`keep` again on the same console.

## Cause

The worker removes its socket when it ends, which SIGKILL prevents. Any
file in that place was taken for a running session.

## Fix and verification

Fixed in `d714358`. A socket that refuses connections is replaced. The
worker already holds the console, so no other can be starting there. A
live session's socket, or another kind of file, is still left alone.
Tests: `tests/native_preview.lua` in tam-monitor, with a simulated display.
Not yet checked in a build Fred runs.
