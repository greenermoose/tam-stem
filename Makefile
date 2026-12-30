LUA ?= lua5.5
PREFIX ?= $(HOME)/.local
CULTIVAR_VERSION ?=
CULTIVAR_NAME ?=
TIMING ?= 1
export TIMING

# The timer needs Lua 5.5 with the bit and ffi modules that tam-moon installs.
# Without them, or with "make MAKE_TIMER=", the same stages run without
# progress lines, times, stall checks or the block on sudo and pkexec in tests.
ifneq ($(origin MAKE_TIMER),command line)
MAKE_TIMER  := $(LUA) $(CURDIR)/tools/make-timer.lua
ifneq ($(shell TAM_MAKE_STAGE_WAIT_FILE= $(MAKE_TIMER) wait true >/dev/null 2>&1 && echo yes),yes)
MAKE_TIMER  :=
ifeq ($(MAKELEVEL),0)
$(warning no timing, stall checks or root block: $(LUA) cannot load bit and ffi; install tam-moon)
endif
endif
endif
RUN_SESSION  = $(if $(MAKE_TIMER),$(MAKE_TIMER) session,sh -c 'shift; exec "$$@"' _)
RUN_STAGE    = $(if $(MAKE_TIMER),$(MAKE_TIMER) run,sh -c 'shift; exec "$$@"' _)
RUN_EACH     = $(if $(MAKE_TIMER),$(MAKE_TIMER) each,sh -c 'shift; for c; do sh -c "$$c" || exit 1; done' _)
# Build stages use every CPU, or share the jobs of an outer "make -j".
JOBS        ?= $(shell nproc)
PAR          = $(if $(findstring jobserver,$(MAKEFLAGS)),,-j$(JOBS))

INSTALL_COMMANDS := $(patsubst %/Makefile,%,$(wildcard src/commands/*/Makefile))

NATIVE_COMMANDS := tam-boot tam-file-select tam-journal tam-launch-journal tam-meter tam-monitor tam-open tam-vt-screenshot tam-workshop

.PHONY: all _all test _test clean _clean install _install uninstall _uninstall \
	install-product install-commands _install-commands install-data _install-data \
	check-install _check-install check-tools _check-tools $(NATIVE_COMMANDS)

all:
	+@$(RUN_SESSION) "tam-stem: all" $(MAKE) --no-print-directory _all

_all:
	@$(RUN_STAGE) "Build native commands" $(MAKE) $(PAR) --no-print-directory $(NATIVE_COMMANDS)

$(NATIVE_COMMANDS):
	$(MAKE) -C src/commands/$@ all PREFIX=$(PREFIX)

clean:
	+@$(RUN_SESSION) "tam-stem: clean" $(MAKE) --no-print-directory _clean

_clean:
	@$(RUN_STAGE) "Clean native commands" sh -c 'set -e; for cmd in "$$@"; do $(MAKE) -C "src/commands/$$cmd" clean; done' _ $(NATIVE_COMMANDS)

install-commands:
	+@$(RUN_SESSION) "tam-stem: install-commands" $(MAKE) --no-print-directory _install-commands

_install-commands: _all
	@$(RUN_STAGE) "Install commands" sh -c 'set -e; for dir in "$$@"; do $(MAKE) -C "$$dir" install PREFIX="$(PREFIX)" DESTDIR="$(DESTDIR)"; done' _ $(INSTALL_COMMANDS)

install-data:
	+@$(RUN_SESSION) "tam-stem: install-data" $(MAKE) --no-print-directory _install-data

_install-data:
	@$(RUN_STAGE) "Install desktop data" env LUA="$(LUA)" $(LUA) -E src/desktop/install-stem.lua --prefix "$(PREFIX)" --destdir "$(DESTDIR)" \
		$(if $(CULTIVAR_VERSION),--cultivar-version "$(CULTIVAR_VERSION)") \
		$(if $(CULTIVAR_NAME),--cultivar-name "$(CULTIVAR_NAME)")

install:
	+@$(RUN_SESSION) "tam-stem: install" $(MAKE) --no-print-directory _install

_install: _install-commands _install-data

install-product:
	+@$(RUN_SESSION) "tam-stem: install-product" $(MAKE) --no-print-directory _install

uninstall:
	+@$(RUN_SESSION) "tam-stem: uninstall" $(MAKE) --no-print-directory _uninstall

_uninstall:
	@$(RUN_STAGE) "Uninstall" sh -c 'printf "%s\n" "tam-stem has no standalone uninstall. Grow manages recorded scion removal." >&2; exit 1'

check-tools:
	+@$(RUN_SESSION) "tam-stem: check-tools" $(MAKE) --no-print-directory _check-tools

_check-tools:
	@$(RUN_STAGE) "Build tool binaries" $(MAKE) $(PAR) --no-print-directory tam-file-select tam-journal
	@$(RUN_STAGE) "tam-journal checks" $(MAKE) -C src/commands/tam-journal check LUA="$(LUA)"
	@$(RUN_STAGE) "tam-file-select tests" env TAM_FILE_SELECT_BIN=src/commands/tam-file-select/build/tam-file-select $(LUA) tests/run.lua tests/tools/test_file_select.lua
	@$(RUN_STAGE) "Man page tests" env TAM_MAN_PAGE=src/commands/tam-journal/tam-journal.1 $(LUA) tests/run.lua tests/tools/test_man.lua

check-install:
	+@$(RUN_SESSION) "tam-stem: check-install" $(MAKE) --no-print-directory _check-install

_check-install:
	@$(RUN_STAGE) "Product install tests" env LUA="$(LUA)" $(LUA) tests/run.lua tests/test_product_install.lua

test:
	+@$(RUN_SESSION) "tam-stem: test" $(MAKE) --no-print-directory _test

_test: _check-tools _check-install
	@$(RUN_STAGE) "Full stem test suite (check-all)" env LUA="$(LUA)" $(LUA) ./tests/check-all
