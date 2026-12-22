APP := build/Perch.app

# Quits a running Perch and waits until it's gone: it may ask for your password first, to let the
# Mac sleep again. Stops after 10 minutes, with nothing replaced.
QUIT := pkill -x -U $$(id -u) Perch 2>/dev/null; n=0; \
	while pgrep -x -U $$(id -u) Perch >/dev/null; do \
		[ $$n -ne 25 ] || echo "› Waiting for Perch to quit…"; \
		[ $$n -lt 3000 ] || { echo "✗ Perch is still running. Quit it and try again."; exit 1; }; \
		sleep 0.2; n=$$((n+1)); \
	done

.PHONY: build debug run install uninstall icon test clean dmg

build:
	@./scripts/build-app.sh

debug:
	@CONFIG=debug ./scripts/build-app.sh

run: build
	@$(QUIT)
	@open $(APP)

install: build
	@$(QUIT)
	@rm -rf /Applications/Perch.app
	@cp -R $(APP) /Applications/Perch.app
	@open /Applications/Perch.app
	@echo "✓ Installed to /Applications/Perch.app"

uninstall:
	@$(QUIT)
	@rm -rf /Applications/Perch.app
	@echo "✓ Removed /Applications/Perch.app (remove the sudoers rule from Perch Settings first, or: sudo rm /etc/sudoers.d/perch)"

icon:
	@./scripts/make-icon.sh

test:
	@swift test

# What a release ships; pushing a tag like v1.2.0 builds it on GitHub (.github/workflows/release.yml).
dmg: build
	@./scripts/make-dmg.sh

clean:
	@rm -rf .build build
