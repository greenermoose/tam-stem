# Commands and text input

## Current ownership

The native input path uses tam-input and libtam-keymap. Commands do not
need a Compose listener.

A command can report the selected input method, change a preference
or help diagnose missing session services. A command that launches a
browser should preserve the browser's argument boundaries and leave
keyboard handling to the running session.

The desktop session in tam-twig owns the input method's lifetime.
tam-pane owns keyboard focus and the lock boundary. The
shared Compose matcher lives in libtam-keymap. Keeping a second
table or a long-running keyboard listener in tam-stem would make
commands depend on a graphical session even for console use.

## Proposed selector

If a selector is added later, have it use the same preference as the
session. Show configured and active choices separately, report a
missing engine and preserve user changes. Test it on a text console
where Wayland and the session bus are absent.

## Fcitx5-only XCompose helper (KB27)

`tam-restart-xcompose` is kept solely for the Fcitx5 input-method
choice. `tam-twig`'s `setup.config.xcompose` menu entry calls it after
editing `~/.XCompose` so `tam-fcitx5.service` reloads the file. The
native `tam-input` / `libtam-keymap` Compose path does not use it.
