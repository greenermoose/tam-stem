PREFIX ?= /usr/local
LUAJIT ?= luajit

.PHONY: check install

check:
	$(LUAJIT) ../../../tests/vendor/tam_test/run.lua tests/test_theme_payload.lua

install:
	install -Dm755 tam-theme-payload $(DESTDIR)$(PREFIX)/bin/tam-theme-payload
	install -Dm644 ../../../LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-theme-payload/LICENSE
