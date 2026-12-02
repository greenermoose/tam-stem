PREFIX ?= $(HOME)/.local
PYTHON ?= python3
CULTIVAR_VERSION ?=
CULTIVAR_NAME ?=

NATIVE_COMMANDS := start tam-boot tam-file-select tam-hardware tam-journal tam-launch-journal tam-meter tam-monitor tam-open

.PHONY: all test clean install install-product install-commands install-data uninstall check-install check-tools $(NATIVE_COMMANDS)

all: $(NATIVE_COMMANDS)

$(NATIVE_COMMANDS):
	$(MAKE) -C src/commands/$@ all PREFIX=$(PREFIX)

clean:
	@set -e; for cmd in $(NATIVE_COMMANDS); do \
		$(MAKE) -C src/commands/$$cmd clean; \
	done

install-commands: all
	@set -e; for dir in src/commands/*; do \
		test -f "$$dir/Makefile" || continue; \
		$(MAKE) -C "$$dir" install PREFIX="$(PREFIX)" DESTDIR="$(DESTDIR)"; \
	done

install-data:
	$(PYTHON) -I src/desktop/install-stem.py --prefix "$(PREFIX)" --destdir "$(DESTDIR)" \
		$(if $(CULTIVAR_VERSION),--cultivar-version "$(CULTIVAR_VERSION)") \
		$(if $(CULTIVAR_NAME),--cultivar-name "$(CULTIVAR_NAME)")

install: install-commands install-data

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
