PREFIX ?= /usr/local
LUAJIT ?= luajit

.PHONY: check install

check:
	$(LUAJIT) ../../../tests/vendor/tam_test/run.lua tests/test_claim.lua tests/test_defaults.lua tests/test_work.lua

install:
	install -Dm755 tam-work $(DESTDIR)$(PREFIX)/bin/tam-work
