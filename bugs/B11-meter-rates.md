# B11: tam-meter divides by the wrong time

- **Status:** Fix available
- **Severity:** medium
- **Affected versions:** 0.3.36 and earlier
- **Fixed in:** 0.3.37
- **Reported:** 2026-12-29, found in review by Claude Code
- **Found by:** R1

## What happens

Interrupts and context switches per second are too high when a reading
runs past its window, by up to one interval. In `tam-meter top`, pressing
+ or - gives rates that are far too low.

## What should happen

Rates use the time that passed.

## Steps to reproduce

Compare `tam-meter reading --settle 0 --minutes 0.01 --interval 2` with
`tam-meter now`: 4678 interrupts per second against 1436.

## Cause

Counts were divided by the time that was asked for. The last wait of a
reading also ran past the end. At the usual 10 minutes and 2 seconds the
error is below 0.4%, so earlier energy readings stand.

## Fix and verification

Fixed in `1611dc2`. Tests: `tests/test_cli.lua` in tam-meter.
Not yet checked in a build Fred runs.
