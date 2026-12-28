PREFIX ?= $(HOME)/.local
LUA ?= lua
CC ?= cc
PKG_CONFIG ?= pkg-config
CFLAGS ?= -O2 -g
VERSION := 0.2.0
override CFLAGS += -std=c17 -Wall -Wextra -Wpedantic -Wshadow -D_GNU_SOURCE \
	-DTAM_WORKSHOP_VERSION='"$(VERSION)"' -MMD -MP

ifdef LIBTAM_PREFIX
TUI_CFLAGS := -I$(LIBTAM_PREFIX)/include
TUI_LIBS   := -L$(LIBTAM_PREFIX)/lib -ltam-tui -ltam-actions -ltam-vte -lm -ltam-keymap -ltam
else
TUI_CFLAGS := $(shell $(PKG_CONFIG) --cflags libtam-tui libtam-vte 2>/dev/null)
TUI_LIBS   := $(shell $(PKG_CONFIG) --libs libtam-tui libtam-vte 2>/dev/null)
endif

SOURCES := main.c panel.c designs.c roles.c state.c showcase.c \
	screen.c sandbox.c text.c pane.c cells.c input.c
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
	TAM_WORKSHOP_TEST_BIN=$(CURDIR)/build/tam-workshop $(LUA) ../../../tests/run.lua ../../../tests/test_workshop.lua ../../../tests/test_workshop_text.lua

install: build/tam-workshop
	install -Dm755 build/tam-workshop $(DESTDIR)$(PREFIX)/bin/tam-workshop
	set -e; for file in README README-text status-line/workshop.json \
		status-line/today/design.json status-line/today/screen.json \
		status-line/names/design.json status-line/names/screen.json; do \
		install -Dm644 $(SHARE)/$$file \
			$(DESTDIR)$(PREFIX)/share/tamlinux/workshops/$$file; done

clean:
	rm -rf build

-include $(OBJECTS:.o=.d)
