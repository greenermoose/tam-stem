PREFIX ?= /usr/local
LUA ?= lua5.5

.PHONY: check install

check:
	$(LUA) -e 'assert(loadfile("tam-theme-set-templates"))'
	$(LUA) ../../../tests/vendor/tam_test/run.lua tests/test_templates.lua

install:
	install -Dm755 tam-theme-set-templates $(DESTDIR)$(PREFIX)/bin/tam-theme-set-templates
	install -Dm644 LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-theme-set-templates/LICENSE
