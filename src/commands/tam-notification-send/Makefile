LUAJIT ?= luajit

PREFIX ?= /usr/local

.PHONY: check install

check:
	bash -n tam-notification-send
	$(LUAJIT) ../../../tests/vendor/tam_test/run.lua tests/test_notification_send.lua

install:
	install -Dm755 tam-notification-send $(DESTDIR)$(PREFIX)/bin/tam-notification-send
	install -Dm644 LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-notification-send/LICENSE
