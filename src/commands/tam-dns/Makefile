PREFIX ?= /usr/local
LUAJIT ?= luajit

.PHONY: check install
check:
	bash -n tam-dns
	$(LUAJIT) -bl dns_recovery.lua >/dev/null
install:
	install -Dm755 tam-dns $(DESTDIR)$(PREFIX)/bin/tam-dns
	install -Dm644 dns_recovery.lua $(DESTDIR)$(PREFIX)/share/tamlinux/native/dns_recovery.lua
	install -Dm644 LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-dns/LICENSE
