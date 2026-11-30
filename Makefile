# Agent HUD build entry points. Run `make help` for the list.
SHELL := /bin/bash
BUILD_DIR := .build/release
REPORTER_DEST := $(HOME)/.agenthud/bin/agenthud-report
APP := build/AgentHUD.app
APP_DEST := $(HOME)/Applications/AgentHUD.app
LEGACY_APP := $(HOME)/Applications/AgentWatch.app

.PHONY: help icon build test fake fake-loop fake-clear hooks-diff install-hooks uninstall-hooks hooks-status app run install install-preview install-reporter clean release release-dry-run

help:
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-18s %s\n", $$1, $$2}'

build: ## Build everything (release)
	swift build -c release

test: ## Run unit tests
	swift test

fake: build ## Play a scripted set of fake sessions through the reporter
	scripts/fake-events.sh

fake-loop: build ## Replay fake sessions forever (Ctrl-C ends them)
	scripts/fake-events.sh --loop

# Signed with an Apple Development certificate when this Mac has one, so macOS permissions (Accessibility)
# granted to Agent HUD survive rebuilds and updates; ad-hoc otherwise. Override with SIGN_ID=... (or SIGN_ID=-).
SIGN_ID ?= $(shell security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/{print $$2; exit}')
SIGN := $(if $(SIGN_ID),$(SIGN_ID),-)

app: build ## Assemble and sign build/AgentHUD.app (for local use)
	@rm -rf $(APP)
	@mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	cp $(BUILD_DIR)/AgentHUD $(BUILD_DIR)/agenthud-report $(BUILD_DIR)/agenthud-broker $(APP)/Contents/MacOS/
	cp Resources/AppIcon.icns Resources/PrivacyInfo.xcprivacy $(APP)/Contents/Resources/
	codesign --force --sign "$(SIGN)" --timestamp=none --identifier com.xeratec.agenthud.reporter $(APP)/Contents/MacOS/agenthud-report
	codesign --force --sign "$(SIGN)" --timestamp=none --identifier com.xeratec.agenthud.broker $(APP)/Contents/MacOS/agenthud-broker
	codesign --force --sign "$(SIGN)" --timestamp=none $(APP)
	@echo "built $(APP)"

run: app ## Build and launch the app from build/
	@pkill -x AgentHUD 2>/dev/null; sleep 0.3; open $(APP)

install: app install-reporter ## Install to ~/Applications (plus the reporter); replaces AgentWatch
	@pkill -x AgentHUD 2>/dev/null; pkill -x AgentWatch 2>/dev/null; sleep 0.3
	@if [ -d "$(LEGACY_APP)" ]; then rm -rf "$(LEGACY_APP)" && echo "removed $(LEGACY_APP) (renamed to Agent HUD)"; fi
	@mkdir -p $(HOME)/Applications
	rm -rf $(APP_DEST) && cp -R $(APP) $(APP_DEST)
	open $(APP_DEST)
	@echo "installed $(APP_DEST)"

install-preview: app install-reporter ## Install a local preview to ~/Applications, without automatic Homebrew replacement
	/usr/libexec/PlistBuddy -c 'Add :AgentHUDLocalPreview bool true' $(APP)/Contents/Info.plist
	codesign --force --sign "$(SIGN)" --timestamp=none $(APP)
	@pkill -x AgentHUD 2>/dev/null || true
	@sleep 0.3
	@mkdir -p "$(HOME)/Applications" "$(HOME)/.agenthud/backups/apps"
	@if [ -d "$(APP_DEST)" ]; then mv "$(APP_DEST)" "$(HOME)/.agenthud/backups/apps/AgentHUD-$$(date +%Y%m%d-%H%M%S).app"; fi
	cp -R $(APP) "$(APP_DEST)"
	open "$(APP_DEST)"
	@echo "installed local preview $(APP_DEST)"

fake-clear: build ## End every fake session
	scripts/fake-events.sh --clear

install-reporter: build ## Copy the reporter to ~/.agenthud/bin
	@mkdir -p $(dir $(REPORTER_DEST))
	install -m 0755 $(BUILD_DIR)/agenthud-report $(REPORTER_DEST)
	@echo "installed $(REPORTER_DEST)"

hooks-diff: build ## Show the exact config changes install-hooks would make
	$(BUILD_DIR)/agenthud-report install-hooks --dry-run

install-hooks: install-reporter ## Back up configs, show the diff, confirm, merge hooks in
	$(REPORTER_DEST) install-hooks

uninstall-hooks: build ## Back up configs, show the diff, confirm, remove Agent HUD hooks
	$(BUILD_DIR)/agenthud-report uninstall-hooks

hooks-status: build ## Show whether hooks are installed
	$(BUILD_DIR)/agenthud-report hooks-status

icon: ## Regenerate Resources/AppIcon.icns from scripts/make-icon.swift
	@rm -rf build/AppIcon.iconset && mkdir -p build
	swift scripts/make-icon.swift build/AppIcon.iconset
	iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
	@echo "wrote Resources/AppIcon.icns"

release: ## Publish VERSION=x.y.z: GitHub Release + Homebrew tap (docs/RELEASING.md)
	@test -n "$(VERSION)" || { echo "usage: make release VERSION=1.2.0"; exit 1; }
	scripts/release.sh $(VERSION)

release-dry-run: ## Build the release zip and cask into build/release without publishing
	scripts/release.sh $(or $(VERSION),0.0.0) --dry-run

clean: ## Remove build outputs
	rm -rf .build build

vscode-package: build ## Package the VS Code workspace bridge, including its local broker
	python3 scripts/package-vscode.py

vscode-install: vscode-package ## Install the bridge into VS Code; reload existing windows if requested
	"/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code" --install-extension build/agenthud-workspace-bridge.vsix --force
