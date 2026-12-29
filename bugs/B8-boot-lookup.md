# B8: tam-boot cannot look up another boot

- **Status:** Fix available
- **Severity:** medium
- **Affected versions:** 0.3.36 and earlier
- **Fixed in:** 0.3.37
- **Reported:** 2026-12-29, found in review by Claude Code
- **Found by:** R1

## What happens

`tam-boot -1`, the example in its own help, is refused as an unknown
option. A boot ID from `tam-boot list` gives an empty report. So does a
boot that is not in the journal, and both exit with success.

## What should happen

The number and the ID both find the boot, and a missing boot is an error.

## Steps to reproduce

Run `tam-boot -1`, `tam-boot` with an ID from the list, and
`tam-boot -- -9999`.

## Cause

getopt read `-1` as an option. The ID was copied into 32 bytes, which
leaves room for 31 of its 32 characters. The result of the journal
queries was not looked at.

## Fix and verification

Fixed in `3fcf655`. Tests: `tests/test_cli.lua` in tam-boot, with a
journalctl of its own.
Not yet checked in a build Fred runs.
