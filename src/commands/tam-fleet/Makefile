PREFIX ?= /usr/local
LUA ?= lua

.PHONY: check install
check:
	$(LUA) ../../../tests/vendor/tam_test/run.lua tests/test_fleet.lua

install:
	install -Dm755 tam-fleet $(DESTDIR)$(PREFIX)/bin/tam-fleet
