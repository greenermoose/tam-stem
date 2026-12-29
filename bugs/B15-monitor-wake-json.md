# B15: tam-monitor wake --json can answer without JSON

- **Status:** Fix available
- **Severity:** low
- **Affected versions:** 0.3.36 and earlier
- **Fixed in:** 0.3.37
- **Reported:** 2026-12-29, found in review by Claude Code
- **Found by:** R1

## What happens

When the monitors cannot be listed, `wake NAME --json` prints nothing on
standard output and a plain message on standard error.

## What should happen

The answer is JSON, as for its other errors.

## Steps to reproduce

Run `wake DP-1 --json` where the DRM folder cannot be read.

## Cause

That one error path did not look at the option.

## Fix and verification

Fixed in `d714358`. Test: `tests/native_cli.lua` in tam-monitor.
Not yet checked in a build Fred runs.
