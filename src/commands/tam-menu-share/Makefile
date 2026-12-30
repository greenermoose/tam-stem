include ../script.mk

LUA ?= lua5.5

.PHONY: check-share
check: check-share

check-share:
	$(LUA) ../../../tests/vendor/tam_test/run.lua tests/test_share.lua
