include ../script.mk

LUA ?= lua5.5

.PHONY: check-power
check: check-power

# Covers tam-system-shutdown too.
check-power:
	$(LUA) ../../../tests/vendor/tam_test/run.lua tests/test_power.lua
