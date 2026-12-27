PREFIX ?= $(HOME)/.local
LUA ?= lua
CC ?= cc
PKG_CONFIG ?= pkg-config
CFLAGS ?= -O2 -g
VERSION := 0.1.0
override CFLAGS += -std=c17 -Wall -Wextra -Wpedantic -Wshadow -D_GNU_SOURCE \
	-DTAM_WORKSHOP_VERSION='"$(VERSION)"' -MMD -MP

ifdef LIBTAM_PREFIX
TUI_CFLAGS := -I$(LIBTAM_PREFIX)/include
TUI_LIBS   := -L$(LIBTAM_PREFIX)/lib -ltam-tui -ltam-actions -ltam-keymap -ltam
else
TUI_CFLAGS := $(shell $(PKG_CONFIG) --cflags libtam-tui 2>/dev/null)
TUI_LIBS   := $(shell $(PKG_CONFIG) --libs libtam-tui 2>/dev/null)
endif

SOURCES := main.c panel.c designs.c roles.c state.c showcase.c
OBJECTS := $(SOURCES:%.c=build/%.o)
SHARE   := ../../share/workshops

.PHONY: all check install clean

all: build/tam-workshop

build:
	mkdir -p $@

build/%.o: %.c Makefile | build
	$(CC) $(CFLAGS) $(TUI_CFLAGS) -c $< -o $@

build/tam-workshop: $(OBJECTS)
	$(CC) $(CFLAGS) $(LDFLAGS) $^ $(TUI_LIBS) -o $@

check: build/tam-workshop
	TAM_WORKSHOP_TEST_BIN=$(CURDIR)/build/tam-workshop $(LUA) ../../../tests/run.lua ../../../tests/test_workshop.lua

install: build/tam-workshop
	install -Dm755 build/tam-workshop $(DESTDIR)$(PREFIX)/bin/tam-workshop
	install -Dm644 $(SHARE)/README $(DESTDIR)$(PREFIX)/share/tamlinux/workshops/README

clean:
	rm -rf build

-include $(OBJECTS:.o=.d)
