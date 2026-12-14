PREFIX ?= /usr/local
LUAJIT ?= luajit

.PHONY: check install
check:
	$(LUAJIT) -bl tam-settings-preserve >/dev/null
install:
	install -Dm755 tam-settings-preserve $(DESTDIR)$(PREFIX)/bin/tam-settings-preserve
	install -Dm644 LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-settings-preserve/LICENSE
