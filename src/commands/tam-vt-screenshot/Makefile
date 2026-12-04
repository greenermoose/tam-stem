LUAJIT ?= luajit
CC ?= cc
CFLAGS ?= -O2 -g
override CFLAGS += -std=c17 -Wall -Wextra -Wpedantic -Wshadow -Wvla
LDLIBS := -lpng

PREFIX ?= /usr/local
BIN := build/tam-fb-png

.PHONY: all clean check install

all: $(BIN)

$(BIN): tam-fb-png.c
	@mkdir -p $(@D)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $< $(LDLIBS)

clean:
	rm -rf build

check: $(BIN)
	bash -n tam-vt-screenshot
	$(LUAJIT) ../../../tests/vendor/tam_test/run.lua tests/test_vt_screenshot.lua

install: $(BIN)
	install -Dm755 tam-vt-screenshot $(DESTDIR)$(PREFIX)/bin/tam-vt-screenshot
	install -Dm755 $(BIN) $(DESTDIR)$(PREFIX)/bin/tam-fb-png
	install -Dm644 LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-vt-screenshot/LICENSE
