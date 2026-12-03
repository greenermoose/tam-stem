PREFIX ?= $(HOME)/.local
CC ?= cc
PKG_CONFIG ?= pkg-config
CFLAGS ?= -O2 -Wall -Wextra -Wpedantic
override CFLAGS += -D_GNU_SOURCE

DBUS_CFLAGS := $(shell $(PKG_CONFIG) --cflags dbus-1 2>/dev/null)
DBUS_LIBS   := $(shell $(PKG_CONFIG) --libs dbus-1 2>/dev/null)

ifdef LIBTAM_PREFIX
LIBTAM_CFLAGS := -I$(LIBTAM_PREFIX)/include $(DBUS_CFLAGS)
LIBTAM_LIBS   := -L$(LIBTAM_PREFIX)/lib -ltam-portal -ltam $(DBUS_LIBS)
else
LIBTAM_CFLAGS := $(shell $(PKG_CONFIG) --cflags libtam-portal 2>/dev/null)
LIBTAM_LIBS   := $(shell $(PKG_CONFIG) --libs libtam-portal 2>/dev/null)
endif

.PHONY: all check install clean

all: build/tam-file-select

check: build/tam-file-select
	TAM_FILE_SELECT_BIN=build/tam-file-select luajit ../../../tests/run.lua ../../../tests/tools/test_file_select.lua

build:
	mkdir -p $@

build/tam-file-select: tam-file-select.c | build
	$(CC) $(CFLAGS) $(LIBTAM_CFLAGS) $< $(LIBTAM_LIBS) -o $@

install: build/tam-file-select
	install -Dm755 build/tam-file-select $(DESTDIR)$(PREFIX)/bin/tam-file-select

clean:
	rm -rf build
