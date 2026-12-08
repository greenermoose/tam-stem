PREFIX ?= /usr/local
LUAJIT ?= luajit

.PHONY: check install
check:
	$(LUAJIT) ../../../tests/vendor/tam_test/run.lua tests/test_fleet.lua

install:
	install -Dm755 tam-fleet $(DESTDIR)$(PREFIX)/bin/tam-fleet
