# B10: tam-meter counts guest time twice

- **Status:** Fix available
- **Severity:** low
- **Affected versions:** 0.3.36 and earlier
- **Fixed in:** 0.3.37
- **Reported:** 2026-12-29, found in review by Codex
- **Found by:** R1

## What happens

CPU busy is too high while a virtual machine runs.

## What should happen

Each tick is counted once.

## Steps to reproduce

Read a `/proc/stat` whose guest columns are not zero.

## Cause

The kernel includes guest time in user time, and guest_nice in nice. All
the columns were added together.

## Fix and verification

Fixed in `1611dc2`. Test: `tests/test_meter.c` in tam-meter.
Not yet checked in a build Fred runs.
