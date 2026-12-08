PREFIX ?= $(HOME)/.local
MANDIR ?= $(PREFIX)/share/man
LUAJIT ?= luajit
CC ?= cc
PKG_CONFIG ?= pkg-config
CFLAGS ?= -O2 -Wall -Wextra -Wpedantic -std=c17 -g
override CFLAGS += -D_GNU_SOURCE

ifdef LIBTAM_PREFIX
CORE_CFLAGS := -I$(LIBTAM_PREFIX)/include
CORE_LIBS   := -L$(LIBTAM_PREFIX)/lib -ltam
else
CORE_CFLAGS := $(shell $(PKG_CONFIG) --cflags libtam 2>/dev/null)
CORE_LIBS   := $(shell $(PKG_CONFIG) --libs libtam 2>/dev/null)
endif

.PHONY: all check install clean

all: build/tam-journal

build:
	mkdir -p $@

build/tam-journal: tam-journal.c | build
	$(CC) $(CFLAGS) $(CORE_CFLAGS) $< $(CORE_LIBS) -o $@

check: build/tam-journal
	TAM_JOURNAL_TEST_BIN=$(CURDIR)/build/tam-journal $(LUAJIT) ../../../tests/vendor/tam_test/run.lua tests/test_journal.lua

install: build/tam-journal
	install -Dm755 build/tam-journal $(DESTDIR)$(PREFIX)/bin/tam-journal
	install -Dm644 tam-journal.1 $(DESTDIR)$(MANDIR)/man1/tam-journal.1

clean:
	rm -rf build
