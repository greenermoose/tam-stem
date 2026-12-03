LUAJIT ?= luajit

PREFIX ?= /usr/local

.PHONY: check install
check:
	bash -n tam-vt-screenshot
	$(LUAJIT) ../../../tests/vendor/tam_test/run.lua tests/test_vt_screenshot.lua
install:
	install -Dm755 tam-vt-screenshot $(DESTDIR)$(PREFIX)/bin/tam-vt-screenshot
	install -Dm644 LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-vt-screenshot/LICENSE
