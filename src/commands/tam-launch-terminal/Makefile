PREFIX ?= /usr/local
LUAJIT ?= luajit

.PHONY: check install

check:
	bash -n tam-launch-terminal
	$(LUAJIT) ../../../tests/vendor/tam_test/run.lua tests/test_launchers.lua

install:
	install -Dm755 tam-launch-terminal $(DESTDIR)$(PREFIX)/bin/tam-launch-terminal
	install -Dm644 LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-launch-terminal/LICENSE
