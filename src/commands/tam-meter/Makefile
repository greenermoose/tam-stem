LUA ?= lua5.5

PREFIX ?= /usr/local
CC ?= cc
PKG_CONFIG ?= pkg-config
CFLAGS ?= -O2 -Wall -Wextra -Wpedantic -std=c17
override CFLAGS += -g
# libtam 0.15.0 and later set no feature macros; these sources use GNU
# and POSIX.1-2008 interfaces.
override CPPFLAGS += -D_GNU_SOURCE

LIBTAM_PREFIX ?= $(shell \
	if $(PKG_CONFIG) --exists libtam 2>/dev/null; then :; \
	elif test -f "$(HOME)/.local/lib/pkgconfig/libtam.pc"; then printf '%s' "$(HOME)/.local"; fi)

# Once: the export below would make a second lookup answer differently.
LIBTAM_PREFIX := $(LIBTAM_PREFIX)
ifneq ($(strip $(LIBTAM_PREFIX)),)
LIBTAM_CFLAGS = -I$(LIBTAM_PREFIX)/include
LIBTAM_LIBS = -L$(LIBTAM_PREFIX)/lib -ltam
PKG_CONFIG_PATH := $(LIBTAM_PREFIX)/lib/pkgconfig:$(PKG_CONFIG_PATH)
export PKG_CONFIG_PATH
else
LIBTAM_CFLAGS = $(shell $(PKG_CONFIG) --cflags libtam)
LIBTAM_LIBS = $(shell $(PKG_CONFIG) --libs libtam)
endif

SRCS = tam-meter.c sensors.c process.c stats.c report.c live.c
OBJS = $(patsubst %.c,build/%.o,$(SRCS))

.PHONY: all check install clean

all: build/tam-meter

build:
	mkdir -p $@

build/%.o: %.c | build
	$(CC) $(CPPFLAGS) $(CFLAGS) $(LIBTAM_CFLAGS) -I. -MMD -MP -c $< -o $@

build/tam-meter: $(OBJS)
	$(CC) $(CPPFLAGS) $(CFLAGS) $(OBJS) $(LIBTAM_LIBS) -lm -o $@

-include $(OBJS:.o=.d)

build/test_meter: tests/test_meter.c sensors.c process.c stats.c report.c sensors.h stats.h report.h | build
	$(CC) $(CPPFLAGS) $(CFLAGS) $(LIBTAM_CFLAGS) -I. \
		tests/test_meter.c sensors.c process.c stats.c report.c $(LIBTAM_LIBS) -lm -o $@

check: build/tam-meter build/test_meter
	./build/test_meter
	$(LUA) ../../../tests/vendor/tam_test/run.lua tests/test_cli.lua

install: build/tam-meter
	install -Dm755 build/tam-meter $(DESTDIR)$(PREFIX)/bin/tam-meter
	install -Dm644 README $(DESTDIR)$(PREFIX)/share/doc/tam-meter/README
	install -Dm644 ../../../LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-meter/LICENSE

clean:
	rm -rf build
