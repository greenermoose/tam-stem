PREFIX ?= /usr/local
LUAJIT ?= luajit

.PHONY: check install

check:
	$(LUAJIT) -e 'assert(loadfile("tam-theme-set-templates"))'
	$(LUAJIT) ../../../tests/vendor/tam_test/run.lua tests/test_templates.lua

install:
	install -Dm755 tam-theme-set-templates $(DESTDIR)$(PREFIX)/bin/tam-theme-set-templates
	install -Dm644 LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-theme-set-templates/LICENSE
