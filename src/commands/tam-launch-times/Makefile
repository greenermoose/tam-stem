PREFIX ?= /usr/local
LUA ?= lua

.PHONY: check install

check:
	$(LUA) ../../../tests/vendor/tam_test/run.lua tests/test_launch_times.lua

install:
	install -Dm755 tam-launch-times $(DESTDIR)$(PREFIX)/bin/tam-launch-times
