include ../script.mk

LUA ?= lua

.PHONY: check-restart
check: check-restart

check-restart:
	$(LUA) ../../../tests/vendor/tam_test/run.lua tests/test_restart.lua
