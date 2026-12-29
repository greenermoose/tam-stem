# Testing a change

1. Run make in the command directory and make check there to exercise
   the working files. For example, make -C src/commands/tam-monitor check
   links the hardware and preview fixtures with the production objects.
2. Run lua tests/run.lua tests/test_c_size.lua after adding new sources
   to Git. It counts physical lines in tracked C files and headers,
   including fixtures and a final line without a newline.
3. Use make check-tools for the journal, chooser and manual pages.
   make check-install exercises product data installation. For the full
   install, pass a disposable absolute DESTDIR with PREFIX=/usr to
   make install and inspect the resulting usr tree.
4. Run make test after committing. Its check-all stage creates a clean
   clone of HEAD. An uncommitted change can therefore miss that stage.
   Read the revision, failures and skip reasons in the summary.

## What the fixtures prove

* Boot and meter fixtures substitute journal and kernel inputs. Exercise
  missing fields, counter resets, process churn and ordering here.
* Monitor wrappers simulate access, timeouts, hotplug and recovery. They
  need private sockets and cannot prove physical standby or console fit.
* Workshop tests use private homes, pseudo-terminals and helper programs.
  The text tests also need the example workshops from src/share.
* Opener tests supply stub executables on PATH and check argument lists.
  Framebuffer tests feed raw pixels to the encoder.

The optional lua tests/check-all --proofs run adds headless GTK and
private D-Bus checks. Some chains need sibling libtam and tam-twig
checkouts. Report skipped checks separately from successful ones.
