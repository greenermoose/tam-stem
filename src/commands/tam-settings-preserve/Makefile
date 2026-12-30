PREFIX ?= /usr/local
LUA ?= lua5.5

.PHONY: check install
check:
	$(LUA) -e 'assert(loadfile("tam-settings-preserve"))'
install:
	install -Dm755 tam-settings-preserve $(DESTDIR)$(PREFIX)/bin/tam-settings-preserve
	install -Dm644 LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-settings-preserve/LICENSE
