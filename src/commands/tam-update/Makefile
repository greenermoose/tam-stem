PREFIX ?= /usr/local
LUA ?= lua5.5
.PHONY: check install
check:
	bash -n tam-update
	$(LUA) ../../../tests/vendor/tam_test/run.lua tests/test_update.lua
install:
	install -Dm755 tam-update $(DESTDIR)$(PREFIX)/bin/tam-update
	install -Dm644 LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-update/LICENSE
