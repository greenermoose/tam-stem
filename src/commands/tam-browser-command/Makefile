PREFIX ?= /usr/local
LUAJIT ?= luajit

.PHONY: check install

check:
	$(LUAJIT) ../../../tests/vendor/tam_test/run.lua tests/test_browser_chain.lua

install:
	install -Dm755 tam-browser-command $(DESTDIR)$(PREFIX)/bin/tam-browser-command
	install -Dm644 LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-browser-command/LICENSE
