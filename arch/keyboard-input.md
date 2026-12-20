# Commands and text input

Design proposal, 2026-12-19. No new command is required for Compose.

A command can report the selected input method, change a preference
or help diagnose missing session services. A command that launches a
browser should preserve the browser's argument boundaries and leave
keyboard handling to the running session.

The desktop session in tam-twig owns the input method's lifetime.
tam-pane owns keyboard focus and the lock boundary. The proposed
shared Compose matcher belongs in libtam-keymap. Keeping a second
table or a long-running keyboard listener in tam-stem would make
commands depend on a graphical session even for console use.

If a selector is added later, have it use the same preference as the
session. Show configured and active choices separately, report a
missing engine and preserve user changes. Test it on a text console
where Wayland and the session bus are absent.
