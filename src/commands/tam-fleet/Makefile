PREFIX ?= /usr/local
LUA ?= lua5.5

.PHONY: check install
check:
	$(LUA) ../../../tests/vendor/tam_test/run.lua tests/test_fleet.lua

install:
	install -Dm755 tam-fleet $(DESTDIR)$(PREFIX)/bin/tam-fleet
