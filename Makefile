PREFIX ?= $(HOME)/.local
PYTHON ?= python3
CULTIVAR_VERSION ?=
CULTIVAR_NAME ?=

# These commands target the retired session. Keep the source for older deliveries.
LEGACY_COMMANDS := tam-dev tam-hyprland-monitor-internal-mirror tam-hyprland-monitor-modeless \
	tam-hyprland-monitor-watch tam-hyprland-reload-guard tam-hyprland-toggle \
	tam-hyprland-toggle-disabled tam-hyprland-toggle-enabled tam-hyprland-window-gaps-toggle \
	tam-hyprland-window-single-square-aspect-toggle
INSTALL_COMMANDS := $(filter-out $(addprefix src/commands/,$(LEGACY_COMMANDS)), \
	$(patsubst %/Makefile,%,$(wildcard src/commands/*/Makefile)))

NATIVE_COMMANDS := tam-boot tam-file-select tam-journal tam-launch-journal tam-meter tam-monitor tam-open tam-sleep-watch

.PHONY: all test clean install install-product install-capture-portal install-commands install-data uninstall check-install check-tools $(NATIVE_COMMANDS)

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
	$(PYTHON) -I src/desktop/install-stem.py --prefix "$(PREFIX)" --destdir "$(DESTDIR)" \
		$(if $(CULTIVAR_VERSION),--cultivar-version "$(CULTIVAR_VERSION)") \
		$(if $(CULTIVAR_NAME),--cultivar-name "$(CULTIVAR_NAME)")

install-capture-portal:
	$(MAKE) -C src/desktop/capture-portal install PREFIX="$(PREFIX)" DESTDIR="$(DESTDIR)"

install: install-commands install-data install-capture-portal

install-product: install

uninstall:
	rm -rf "$(DESTDIR)$(PREFIX)/share/tamlinux"
	rm -f "$(DESTDIR)$(PREFIX)/bin/tam-file-select" "$(DESTDIR)$(PREFIX)/bin/tam-journal"
	rm -f "$(DESTDIR)$(PREFIX)/share/man/man1/tam-journal.1"

check-tools: tam-file-select tam-journal
	$(MAKE) -C src/commands/tam-journal check
	./tests/tools/test_file_select.sh src/commands/tam-file-select/build/tam-file-select
	./tests/tools/test_man.sh src/commands/tam-journal/tam-journal.1

check-install:
	$(PYTHON) -B -m unittest discover -s tests -p test_product_install.py -v

test: check-tools check-install
	./tests/check-all
