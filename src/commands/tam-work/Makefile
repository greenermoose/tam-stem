PREFIX ?= /usr/local
LUA ?= lua5.5

.PHONY: check install

check:
	$(LUA) ../../../tests/vendor/tam_test/run.lua tests/test_claim.lua tests/test_defaults.lua tests/test_work.lua

install:
	install -Dm755 tam-work $(DESTDIR)$(PREFIX)/bin/tam-work
