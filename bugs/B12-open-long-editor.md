# B12: tam-open writes past an array with a long EDITOR

- **Status:** Fix available
- **Severity:** medium
- **Affected versions:** 0.3.36 and earlier
- **Fixed in:** 0.3.37
- **Reported:** 2026-12-29, found in review by Codex
- **Found by:** R1

## What happens

With seven or more words in `EDITOR`, tam-open writes one pointer past the
end of an array.

## What should happen

Seven words work.

## Steps to reproduce

Set `EDITOR` to a program and six arguments and open a text file, in a
build with AddressSanitizer.

## Cause

Seven words, the file and the closing NULL need nine places; there were
eight.

## Fix and verification

Fixed in `313018e`. Test: `tests/test_cli.lua` in tam-open.
Not yet checked in a build Fred runs.
