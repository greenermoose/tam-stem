# B13: tam-open reports a failure when the pager is left early

- **Status:** Fix available
- **Severity:** low
- **Affected versions:** 0.3.36 and earlier
- **Fixed in:** 0.3.37
- **Reported:** 2026-12-29, found in review by Claude Code
- **Found by:** R1

## What happens

Leaving the pager before the end of a long file prints "detected type" and
exits with 141.

## What should happen

Leaving the pager is not a failure.

## Steps to reproduce

Without tam-dump or hexyl, open a large binary file on a text console and
press q.

## Cause

The program that writes to the pager ends with SIGPIPE, and its status
was returned.

## Fix and verification

Fixed in `313018e`: SIGPIPE from the writer is not a failure, and other
errors still are. Test: `tests/test_cli.lua` in tam-open.
Not yet checked in a build Fred runs.
