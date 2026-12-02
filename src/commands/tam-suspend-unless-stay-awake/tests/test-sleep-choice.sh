#!/bin/bash
# tam-suspend-unless-stay-awake picks hibernation only where logind allows it.
# Stubs replace the lock helper, busctl, systemctl and logger.
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/state/tamlinux"
cat > "$work/bin/busctl" <<'S'
#!/bin/sh
if [ "$1" = get-property ]; then
    [ "${BLOCKED:-}" = fail ] && exit 1
    printf 's "%s"\n' "${BLOCKED:-}"
    exit 0
fi
[ "${CAN:-}" = fail ] && exit 1
printf 's "%s"\n' "$CAN"
S
cat > "$work/bin/systemctl" <<'S'
#!/bin/sh
printf '%s\n' "$*" > "$CALLED"
S
printf '#!/bin/sh\ncat >/dev/null\n' > "$work/bin/logger"
printf '#!/bin/sh\nexit "${LOCK_STATUS:-0}"\n' > "$work/bin/tam-system-sleep-lock"
chmod +x "$work/bin/"*
failed=0
check() {  # can-answer stay-awake expected
  rm -f "$work/called" "$work/state/tamlinux/stay-awake"
  [[ $2 == on ]] && : > "$work/state/tamlinux/stay-awake"
  CAN=$1 BLOCKED=${4:-} LOCK_STATUS=${5:-0} CALLED="$work/called" XDG_STATE_HOME="$work/state" TAMLINUX_STAY_AWAKE_FILE= \
    PATH="$work/bin:$PATH" bash "$here/tam-suspend-unless-stay-awake" >/dev/null 2>&1
  local got; got="$(cat "$work/called" 2>/dev/null || echo none)"
  if [[ $got == "$3" ]]; then echo "ok: can=$1 stay-awake=$2 -> $got"
  else echo "FAIL: can=$1 stay-awake=$2 -> $got (expected $3)"; failed=1; fi
}
check yes off "--check-inhibitors=yes suspend-then-hibernate"
check na off "--check-inhibitors=yes suspend"
check no off "--check-inhibitors=yes suspend"
check fail off "--check-inhibitors=yes suspend"
check yes on none
check yes off none sleep:idle
check yes off none fail
check yes off none "" 1
exit $failed
