LUA ?= lua
PREFIX ?= $(HOME)/.local
CULTIVAR_VERSION ?=
CULTIVAR_NAME ?=

INSTALL_COMMANDS := $(patsubst %/Makefile,%,$(wildcard src/commands/*/Makefile))

NATIVE_COMMANDS := tam-boot tam-file-select tam-journal tam-launch-journal tam-meter tam-monitor tam-open tam-vt-screenshot

.PHONY: all test clean install uninstall install-product install-commands install-data uninstall check-install check-tools $(NATIVE_COMMANDS)

all: $(NATIVE_COMMANDS)

$(NATIVE_COMMANDS):
	$(MAKE) -C src/commands/$@ all PREFIX=$(PREFIX)

clean:
	@set -e; for cmd in $(NATIVE_COMMANDS); do \
		$(MAKE) -C src/commands/$$cmd clean; \
	done

install-commands: all
	@set -e; for dir in $(INSTALL_COMMANDS); do \
		$(MAKE) -C "$$dir" install PREFIX="$(PREFIX)" DESTDIR="$(DESTDIR)"; \
	done

install-data:
	LUA="$(LUA)" $(LUA) -E src/desktop/install-stem.lua --prefix "$(PREFIX)" --destdir "$(DESTDIR)" \
		$(if $(CULTIVAR_VERSION),--cultivar-version "$(CULTIVAR_VERSION)") \
		$(if $(CULTIVAR_NAME),--cultivar-name "$(CULTIVAR_NAME)")

install: install-commands install-data

install-product: install

uninstall:
	@printf '%s\n' 'tam-stem has no standalone uninstall. Grow manages recorded scion removal.' >&2
	@exit 1

check-tools: tam-file-select tam-journal
	$(MAKE) -C src/commands/tam-journal check LUA="$(LUA)"
	TAM_FILE_SELECT_BIN=src/commands/tam-file-select/build/tam-file-select $(LUA) tests/run.lua tests/tools/test_file_select.lua
	TAM_MAN_PAGE=src/commands/tam-journal/tam-journal.1 $(LUA) tests/run.lua tests/tools/test_man.lua

check-install:
	LUA="$(LUA)" $(LUA) tests/run.lua tests/test_product_install.lua

test: check-tools check-install
	LUA="$(LUA)" $(LUA) ./tests/check-all
