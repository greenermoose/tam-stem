include ../script.mk

LUA ?= lua

.PHONY: check-share
check: check-share

check-share:
	$(LUA) ../../../tests/vendor/tam_test/run.lua tests/test_share.lua
