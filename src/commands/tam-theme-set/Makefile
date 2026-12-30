PREFIX ?= /usr/local
LUA ?= lua5.5
.PHONY: check install
check:
	bash -n tam-theme-set
	@if [ -z "$(TAM_CHECK_ALL)" ]; then \
		$(LUA) ../../../tests/run.lua ../../../tests/test_theme_ownership.lua; \
	fi
	$(LUA) ../../../tests/vendor/tam_test/run.lua tests/test_gtk4_adapter.lua
install:
	install -Dm755 tam-theme-set $(DESTDIR)$(PREFIX)/bin/tam-theme-set
	install -Dm644 ../../../LICENSE $(DESTDIR)$(PREFIX)/share/licenses/tam-theme-set/LICENSE
	install -Dm644 ../../desktop/theme/engine.lua $(DESTDIR)$(PREFIX)/share/tamlinux/theme/engine.lua
