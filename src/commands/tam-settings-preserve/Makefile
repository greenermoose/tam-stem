PREFIX ?= /usr/local
LUAJIT ?= luajit

.PHONY: check install
check:
	$(LUAJIT) -bl tam-settings-preserve >/dev/null
install:
	install -Dm755 tam-settings-preserve $(DESTDIR)$(PREFIX)/bin/tam-settings-preserve
	install -Dm644 ../../desktop/lua/tam_stem/json.lua $(DESTDIR)$(PREFIX)/share/tamlinux/lua/tam_stem/json.lua
	install -Dm644 ../../desktop/lua/tam_stem/posix.lua $(DESTDIR)$(PREFIX)/share/tamlinux/lua/tam_stem/posix.lua
	install -Dm644 LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-settings-preserve/LICENSE
