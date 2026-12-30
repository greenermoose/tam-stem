PREFIX ?= /usr/local
LUA ?= lua5.5
CC ?= cc
PKG_CONFIG ?= pkg-config
CFLAGS ?= -O2 -Wall -Wextra -Wpedantic -std=c17
override CFLAGS += -g
LIBTAM_PREFIX ?= $(shell $(PKG_CONFIG) --atleast-version=0.4.1 libtam-display-session 2>/dev/null || \
	{ test -f "$(HOME)/.local/lib/pkgconfig/libtam-display-session.pc" && printf '%s' "$(HOME)/.local"; })
DISPLAY_MIN_VERSION = 0.4.1
SESSION_PC := $(if $(shell $(PKG_CONFIG) --exists libsystemd 2>/dev/null && echo yes),libsystemd,libelogind)
SESSION_CFLAGS = $(shell $(PKG_CONFIG) --cflags $(SESSION_PC))
SESSION_LIBS = $(shell $(PKG_CONFIG) --libs $(SESSION_PC)) -lm
ifneq ($(strip $(LIBTAM_PREFIX)),)
DISPLAY_CFLAGS = -I$(LIBTAM_PREFIX)/include
DISPLAY_ARCHIVE = $(LIBTAM_PREFIX)/lib/libtam-display.a
DISPLAY_LIBS = $(LIBTAM_PREFIX)/lib/libtam-display-session.a $(DISPLAY_ARCHIVE) $(LIBTAM_PREFIX)/lib/libtam.a $(SESSION_LIBS)
else
DISPLAY_CFLAGS = $(shell $(PKG_CONFIG) --cflags libtam-display 2>/dev/null)
DISPLAY_LIBS = $(shell $(PKG_CONFIG) --libs libtam-display-session libtam 2>/dev/null) -lm
DISPLAY_ARCHIVE = $(shell $(PKG_CONFIG) --variable=libdir libtam-display 2>/dev/null)/libtam-display.a
endif

.PHONY: all check install native check-native check-preview check-events display-api clean FORCE
all: build/tam-monitor
native: build/tam-monitor

build:
	mkdir -p $@

display-api:
ifneq ($(strip $(LIBTAM_PREFIX)),)
	@test -f '$(LIBTAM_PREFIX)/include/tam_display.h' -a -f '$(DISPLAY_ARCHIVE)' -a -f '$(LIBTAM_PREFIX)/lib/libtam-display-session.a' -a -f '$(LIBTAM_PREFIX)/lib/pkgconfig/libtam-display-session.pc' || \
		{ echo 'Missing libtam-display development files under LIBTAM_PREFIX' >&2; exit 1; }
	@PKG_CONFIG_PATH='$(LIBTAM_PREFIX)/lib/pkgconfig:$(PKG_CONFIG_PATH)' $(PKG_CONFIG) --atleast-version=$(DISPLAY_MIN_VERSION) libtam-display-session || \
		{ echo 'Need libtam-display >= $(DISPLAY_MIN_VERSION), including its pkg-config metadata' >&2; exit 1; }
	@PKG_CONFIG_PATH='$(LIBTAM_PREFIX)/lib/pkgconfig:$(PKG_CONFIG_PATH)' $(PKG_CONFIG) --atleast-version=0.20.7 libtam || \
		{ echo 'Need libtam >= 0.20.7' >&2; exit 1; }
else
	@$(PKG_CONFIG) --atleast-version=$(DISPLAY_MIN_VERSION) libtam-display-session || \
		{ echo 'Need libtam-display >= $(DISPLAY_MIN_VERSION); set PKG_CONFIG_PATH or LIBTAM_PREFIX' >&2; exit 1; }
	@$(PKG_CONFIG) --atleast-version=0.20.7 libtam || \
		{ echo 'Need libtam >= 0.20.7' >&2; exit 1; }
endif

build/.native-flags: FORCE | build
	@printf '%s\n' '$(CC) $(CPPFLAGS) $(CFLAGS) $(DISPLAY_CFLAGS) $(DISPLAY_LIBS)' > $@.tmp
	@cmp -s $@.tmp $@ && rm $@.tmp || mv $@.tmp $@

# API check runs first even when the development package is missing. The
# archive and generated header dependencies also invalidate existing clients.
NATIVE_SRCS = native.c native-console.c native-hw.c native-preview.c worker.c supervisor.c blank-guard.c native-tui.c native-events.c
NATIVE_OBJS = $(patsubst %.c,build/%.o,$(NATIVE_SRCS))
SESSION_ARCHIVE = $(dir $(DISPLAY_ARCHIVE))libtam-display-session.a
build/%.o: %.c build/.native-flags | display-api
	$(CC) $(CPPFLAGS) $(CFLAGS) $(DISPLAY_CFLAGS) -MMD -MP -c $< -o $@

build/tam-monitor: $(NATIVE_OBJS) $(wildcard $(DISPLAY_ARCHIVE) $(SESSION_ARCHIVE) $(dir $(DISPLAY_ARCHIVE))libtam.a) | display-api
	$(CC) $(CPPFLAGS) $(CFLAGS) $(NATIVE_OBJS) $(DISPLAY_LIBS) -o $@

-include $(NATIVE_OBJS:.o=.d)

HW_WRAPS = tam_monitor_sysfs_drm_path tam_monitor_sysfs_graphics_path tam_monitor_dev_path tam_monitor_fb_get_var tam_monitor_fb_put_var tam_monitor_sysfs_backlight_path tam_monitor_consoleblank_path tam_monitor_run_tool tam_display_inspect_fd tam_vt_open tam_vt_check tam_vt_check_restore tam_vt_blank tam_vt_wake tam_vt_idle_path tam_vt_close
check-native: native
	$(CC) $(CPPFLAGS) $(CFLAGS) $(DISPLAY_CFLAGS) $(NATIVE_OBJS) tests/native-fixture.c $(DISPLAY_LIBS) \
		$(foreach s,$(HW_WRAPS),-Wl,--wrap=$(s)) -o build/tam-monitor-fixture
	$(LUA) ../../../tests/vendor/tam_test/run.lua tests/native_cli.lua

PREVIEW_WRAPS = poll timerfd_settime tam_monitor_console_writable tam_monitor_console_lit_area tam_monitor_console_set_area tam_monitor_hotplug_open tam_monitor_hotplug_event tam_vt_open tam_vt_check tam_vt_check_restore tam_vt_claim tam_vt_release tam_vt_close tam_vt_blank tam_vt_wake tam_display_map_console_fb tam_display_session_open tam_display_session_device tam_display_session_bus_fd tam_display_session_bus_events tam_display_session_dispatch tam_display_session_check tam_display_session_check_restore tam_display_session_close tam_display_capture_fd tam_display_state_verify_console_fb tam_display_state_set_access_check tam_display_state_keep tam_display_state_blank tam_display_state_wake tam_display_state_is_detached tam_display_state_recovery_required tam_display_state_restore tam_display_state_free
check-preview: native
	$(CC) $(CPPFLAGS) $(CFLAGS) $(DISPLAY_CFLAGS) $(NATIVE_OBJS) tests/native-preview-fixture.c $(DISPLAY_LIBS) $(foreach s,$(PREVIEW_WRAPS),-Wl,--wrap=$(s)) -o build/tam-monitor-preview-fixture
	$(LUA) ../../../tests/vendor/tam_test/run.lua tests/native_preview.lua

check-events: | build
	$(CC) $(CPPFLAGS) $(CFLAGS) -I. tests/native_events.c native-events.c -o build/test-native-events
	./build/test-native-events

check: check-native check-preview check-events
	$(LUA) ../../../tests/vendor/tam_test/run.lua tests/test_monitor.lua

install: build/tam-monitor
	install -Dm755 build/tam-monitor $(DESTDIR)$(PREFIX)/bin/tam-monitor
	install -Dm644 README $(DESTDIR)$(PREFIX)/share/doc/tam-monitor/README
	install -Dm644 ../../../LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-monitor/LICENSE

clean:
	rm -rf build
