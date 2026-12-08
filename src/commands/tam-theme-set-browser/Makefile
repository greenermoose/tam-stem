PREFIX ?= /usr/local
LUAJIT ?= luajit
.PHONY: check install
check:
	bash -n tam-theme-set-browser
	$(LUAJIT) ../../../tests/vendor/tam_test/run.lua tests/test_client.lua tests/test_refresh.lua
install:
	install -Dm644 refresh.lua $(DESTDIR)$(PREFIX)/share/tamlinux/browser-refresh.lua
	install -Dm755 tam-theme-set-browser $(DESTDIR)$(PREFIX)/bin/tam-theme-set-browser
	install -Dm644 ../../../LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-theme-set-browser/LICENSE
