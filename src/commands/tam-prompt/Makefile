LUAJIT ?= luajit
PREFIX ?= /usr/local

.PHONY: check install
check:
	bash -n tam-prompt
	$(LUAJIT) ../../../tests/vendor/tam_test/run.lua tests/test_prompt.lua
install:
	install -Dm755 tam-prompt $(DESTDIR)$(PREFIX)/bin/tam-prompt
	install -Dm644 LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-prompt/LICENSE
