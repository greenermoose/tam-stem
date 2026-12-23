# P05 — Ask for the password on a text console

**Status** — Done in source, 0.3.16 ([W53](../work/W53-console-password)).
Open: Fred's desktop check. The text below is the plan as written.

## Goal

Commands here that need administrator rights accept the right password on a
text console on Arch, not only on the desktop.

## The problem

Log in on a text console on Arch and run `tam-pkg-add tree`. It asks for the
password, then refuses the right one:

    ==== AUTHENTICATION FAILED ====
    Error executing command as another user: Not authorized

The journal says `No session for cookie`. This was seen on 2026-12-23 in a
virtual machine with polkit 128-1 and systemd 262.2-1, as a user in the
`wheel` group. Plain `pkexec id -un` failed the same way, on tty1 and on a
second console.

**Likely cause.** `pkexec` has its own text prompt, which runs as root. On
Arch, systemd starts polkit's password helper through a socket. Polkit then
seems to want the answer from the user, and gets it from root. Nobody has
checked this in polkit's source. The fix below is tested, whatever the exact
cause.

**Where it does not happen.** On the desktop, the password window answers
instead. `sudo` works. Alpine, Void and Gentoo have not been checked.

## The fix that works

Start polkit's separate text prompt, `pkttyagent`, as the user. Wait until
polkit has registered it, run `pkexec`, then stop the prompt. Grow does this
since tam-bud 0.102.5. Read
[elevate.lua](https://github.com/greenermoose/tam-bud/blob/dev/grow/lua/tam_grow/elevate.lua)
and its record,
[W119](https://github.com/greenermoose/tam-bud/blob/dev/work/W119-pkexec-on-a-console).

This is the same script as a file. Grow runs the same text through `sh -c`;
this file itself has not been run:

    #!/bin/sh
    # Run a command with pkexec, asking for the password on this terminal
    # when there is no desktop to ask.
    agent=
    trap '[ -z "$agent" ] || kill "$agent" 2>/dev/null' EXIT
    trap 'exit 130' INT
    trap 'exit 143' HUP TERM
    if [ -z "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ] &&
        [ -x /usr/bin/pkttyagent ] && (: </dev/tty) 2>/dev/null; then
        agent=$(/usr/bin/pkttyagent --fallback --process $$ \
            --notify-fd 3 3>&1 >/dev/tty 2>&1 & echo $!)
    fi
    /usr/bin/pkexec "$@"

Four details matter:

- **`pkexec` must be a direct child of this script.** Polkit looks for the
  prompt registered for the parent of `pkexec`, which is `$$`. Do not use
  `exec`, and put nothing such as `timeout` between them.
- **The `$( )` is the wait.** `pkttyagent` closes descriptor 3 once polkit
  has registered it, and that ends the `$( )`. Do not add a sleep.
- **The desktop is left alone.** With `WAYLAND_DISPLAY` or `DISPLAY` set,
  the script only runs `pkexec`, as today.
- **The exit status is that of `pkexec`.** Keep the traps, so that Ctrl-C
  does not leave a prompt running.

## The work

Add one small helper command and use it in the six commands below. A
suggestion is `src/commands/tam-pkexec/`, made like `tam-pkg-add`: a script
and a two-line Makefile that includes `../script.mk`. Do not copy the script
into each command.

All paths are under `src/commands/`, in a folder with the command's name.
Only `tam-pkg-add` has been seen to fail. The others are here because they
call `pkexec` too.

1. **tam-pkg-add**, line 19. Do this first. `tam-pkg-install` and the setup
   commands for SSH, fingerprint, FIDO2 and hybrid graphics install packages
   through it.
2. **tam-dns**, line 111. `require_root` ends with
   `exec pkexec "$self" "$@"`, so nothing after it runs as the user. Call
   the helper instead and `exit` with its status straight after, or the
   rest of the script would run as the user. Keep `store_copy` as it is: it
   lets root run only the installed copy.
3. **tam-restart-audio**, line 219. It runs `timeout 25s pkexec`. `timeout`
   must go outside the helper. It also puts its command in a background
   process group, which may stop the prompt from reading the terminal;
   `timeout --foreground` may be needed. Test this one with care.
   `tam-audio-tuning` calls it with its output hidden.
4. **tam-theme-set-browser**, line 26. The policy in
   `src/desktop/native/integration/org.tamlinux.native.policy` asks for an
   administrator password. `tests/test_theme_ownership.lua` and the
   command's own `tests/test_client.lua` replace `pkexec` with a stub found
   through `PATH`, so they may need a change.
5. **tam-brightness-display-apple**, lines 57, 89, 130 and 132. Two calls
   are inside pipes with errors hidden, and one use can ask more than once.
   It needs an Apple display, so say so if it cannot be tested.
6. **tam-launch-docker-tui**, line 43. It ends with `exec pkexec` and starts
   a full-screen program. Check that keys and Ctrl-C still reach it.

Line numbers are from commit 10e7a8e. Search again before you start:

    grep -rn pkexec src/commands src/desktop

**Leave alone:** commands that use `sudo`, polkit's rules, and anything in
`/etc/pam.d`. Do not make `pkexec` work without a password.

## Before you start

- Read the workspace's `AGENTS.md` files in full.
- Work on `dev` in the shared clone. Claim only the paths you will change,
  with `tam-work begin --scope PATH --note 'purpose'`.
- Use shell or Lua 5.5. No Python, also not for tests.
- Take the next free version. 0.3.16 is planned for KB27 in
  [P02](P02-keyboard-helpers.md), but whichever lands first takes it. Change
  `VERSION` and `ROADMAP.md`, and add a record in `work/`.
- Push to `dev` only. Do not install anything on Fred's computers.

## Check

1. `make test` and `make check-install` pass. Add tests that the helper
   keeps its arguments and exit status, and starts no prompt when `DISPLAY`
   is set. `tests/grow/test_elevate.lua` in tam-bud is an example.
2. In a virtual machine with Arch, as an ordinary user in `wheel`, logged in
   on a text console:
   - `tam-pkg-add tree` installs the package after the right password
   - a wrong password is refused, with a status that is not 0
   - after Ctrl-C at the prompt, `pgrep pkttyagent` finds nothing and the
     terminal still shows what you type
   - `tam-dns` changes a setting and changes it back
   - `tam-restart-audio` is tried, or the record says why not
3. On a desktop, `tam-pkg-add` still opens the password window. This needs
   Fred. Ask once, when everything else is done.

**Test on a real login.** A container or a command run by an agent has no
login on a console, so it can pass or fail for other reasons.

**For the virtual machine.** The install help in tam-bud has tested steps
for a new Arch disk (`docs/install-help.txt`, "Encrypt the disk when you
install Arch"). Three things cost time on 2026-12-23:

- QEMU's emulated serial port stopped taking typed input. A virtio console
  (`virtconsole`, `/dev/hvc0`) works, and Arch opens a login on it.
- Without a network, start `pacman-init` by hand in the Arch installer,
  after stopping `systemd-time-wait-sync`.
- Check `free -m` and `df /tmp` first. Other sessions may be running virtual
  machines too.

## Done when

The checks pass, the record in `work/` says which of the six commands were
tried on a console and which were not, and this plan's status is updated.

## Open points

None. If a command cannot use the helper, leave it as it is and write down
why.
