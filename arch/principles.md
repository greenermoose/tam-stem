# Design rules

* Keep console commands usable without a graphical session where their
  function allows it. Ask the session for graphical services only on paths
  that need them. The portal chooser, for example, needs a portal backend.
* Keep argument boundaries across launches. Pass an argument vector, use
  absolute paths for local files, and propagate failure to the caller.
  Preserve exit codes that distinguish cancellation from failure.
* Put shared facilities in libtam. Keep policy such as viewer preference,
  process ranking and display selection inside its owning command.
* Give each descriptor, allocation and child process a clear owner. A
  helper borrowing a stream leaves closing it to its caller. Display
  recovery has a separate process so it survives loss of the interface.
* Keep C files and headers below 1,000 lines including comments and tests.
  Split at a change in responsibility. Private headers describe only what
  collaborating translation units need.
* Keep installed filenames, JSON keys and argument order compatible with
  scripts and menus. Test changes with [fixtures](testing.md).
