APP_NAME := Palette
BUNDLE_ID := dev.myleshen.palette
DEBUG_BUNDLE_ID := dev.myleshen.palette.debug
BUILD_DIR := build
APP := $(BUILD_DIR)/$(APP_NAME).app
DEBUG_APP := $(BUILD_DIR)/$(APP_NAME) Debug.app
INSTALL_DIR ?= /Applications
BIN_PATH := $(shell swift build -c release --show-bin-path)
BINARY := $(BIN_PATH)/$(APP_NAME)
DEBUG_BIN_PATH := $(shell swift build --show-bin-path)
DEBUG_BINARY := $(DEBUG_BIN_PATH)/$(APP_NAME)
# The short commit is stamped into Info.plist so About can name the build.
# Missing git (a source tarball, CI without history) just skips the key.
COMMIT := $(shell git rev-parse --short HEAD 2>/dev/null)
# Set CODESIGN_IDENTITY to a "Developer ID Application: …" identity for a
# notarizable build (hardened runtime + secure timestamp + entitlements).
# The default "-" keeps the ad-hoc local build.
CODESIGN_IDENTITY ?= -
ENTITLEMENTS := Resources/Palette.entitlements
SIGN_HARDENED := $(if $(filter -,$(CODESIGN_IDENTITY)),,--options runtime --timestamp)

.PHONY: all build palette app install run test clean debug debug-app layout-check e2e e2e-live e2e-scale specs release-check

all: app

build:
	swift build -c release

palette:
	swift build -c release --product PaletteCLI

# assemble_bundle <bundle> <binary> <bin-dir> <bundle-id> <sign-identity>
define assemble_bundle
	rm -rf "$(1)"
	mkdir -p "$(1)/Contents/MacOS" "$(1)/Contents/Resources"
	@# Keep the dev build out of Spotlight so it does not shadow the installed app.
	touch "$(BUILD_DIR)/.metadata_never_index"
	cp "$(2)" "$(1)/Contents/MacOS/$(APP_NAME)"
	mkdir -p "$(1)/Contents/Helpers"
	cp "$(3)/PaletteCLI" "$(1)/Contents/Helpers/palette"
	chmod +x "$(1)/Contents/Helpers/palette"
	codesign --force --sign "$(5)" $(if $(filter -,$(5)),--requirements '=designated => identifier "$(4)"',--options runtime --timestamp) --identifier "$(4)" "$(1)/Contents/Helpers/palette"
	cp Resources/Info.plist "$(1)/Contents/Info.plist"
	if [ -n "$(COMMIT)" ]; then plutil -insert PaletteCommit -string "$(COMMIT)" "$(1)/Contents/Info.plist"; fi
	cp Resources/AppIcon.icns "$(1)/Contents/Resources/AppIcon.icns"
	cp -R Resources/Themes "$(1)/Contents/Resources/Themes"
	cp -R Resources/Providers "$(1)/Contents/Resources/Providers"
	cp -R Resources/Examples "$(1)/Contents/Resources/Examples"
	cp -R Resources/Plugins "$(1)/Contents/Resources/Plugins"
	cp -R Resources/Skills "$(1)/Contents/Resources/Skills"
	cp "$(3)/BitwardenPlugin" "$(1)/Contents/Resources/Plugins/bitwarden/bitwarden-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/bitwarden/bitwarden-plugin"
	cp "$(3)/SnippetsPlugin" "$(1)/Contents/Resources/Plugins/snip/snippets-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/snip/snippets-plugin"
	cp "$(3)/ThemePlugin" "$(1)/Contents/Resources/Plugins/theme/theme-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/theme/theme-plugin"
	cp "$(3)/GitHubPlugin" "$(1)/Contents/Resources/Plugins/github/github-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/github/github-plugin"
	cp "$(3)/FilesPlugin" "$(1)/Contents/Resources/Plugins/neo/files-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/neo/files-plugin"
	cp "$(3)/FilesPlugin" "$(1)/Contents/Resources/Plugins/neof/files-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/neof/files-plugin"
	cp "$(3)/CapturePlugin" "$(1)/Contents/Resources/Plugins/shot/capture-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/shot/capture-plugin"
	cp "$(3)/CapturePlugin" "$(1)/Contents/Resources/Plugins/rec/capture-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/rec/capture-plugin"
	cp "$(3)/UtilsPlugin" "$(1)/Contents/Resources/Plugins/utils/utils-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/utils/utils-plugin"
	cp "$(3)/BrowserPlugin" "$(1)/Contents/Resources/Plugins/browser/browser-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/browser/browser-plugin"
	cp "$(3)/PDFPlugin" "$(1)/Contents/Resources/Plugins/pdf/pdf-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/pdf/pdf-plugin"
	cp "$(3)/ImagePlugin" "$(1)/Contents/Resources/Plugins/image/image-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/image/image-plugin"
	cp "$(3)/ArchivePlugin" "$(1)/Contents/Resources/Plugins/archive/archive-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/archive/archive-plugin"
	cp "$(3)/ChecksumPlugin" "$(1)/Contents/Resources/Plugins/checksum/checksum-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/checksum/checksum-plugin"
	cp "$(3)/DedupePlugin" "$(1)/Contents/Resources/Plugins/dedupe/dedupe-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/dedupe/dedupe-plugin"
	cp "$(3)/BatchRenamePlugin" "$(1)/Contents/Resources/Plugins/batch-rename/batch-rename-plugin"
	chmod +x "$(1)/Contents/Resources/Plugins/batch-rename/batch-rename-plugin"
	@# Nested executables are signed bottom-up themselves (no --deep), so a
	@# Developer ID build notarizes and an ad-hoc one still has valid seals.
	for plugin in \
		"bitwarden/bitwarden-plugin" \
		"snip/snippets-plugin" \
		"theme/theme-plugin" \
		"github/github-plugin" \
		"neo/files-plugin" \
		"neof/files-plugin" \
		"shot/capture-plugin" \
		"rec/capture-plugin" \
		"utils/utils-plugin" \
		"browser/browser-plugin" \
		"pdf/pdf-plugin" \
		"image/image-plugin" \
		"archive/archive-plugin" \
		"checksum/checksum-plugin" \
		"dedupe/dedupe-plugin" \
		"batch-rename/batch-rename-plugin"; do \
		codesign --force --sign "$(5)" $(if $(filter -,$(5)),,--options runtime --timestamp) "$(1)/Contents/Resources/Plugins/$$plugin" || exit 1; \
	done
	if [ -d Resources/Integrations ]; then cp -R Resources/Integrations "$(1)/Contents/Resources/Integrations"; fi
endef

app: build
	$(call assemble_bundle,$(APP),$(BINARY),$(BIN_PATH),$(BUNDLE_ID),$(CODESIGN_IDENTITY))
	codesign --force --sign "$(CODESIGN_IDENTITY)" $(SIGN_HARDENED) $(if $(filter -,$(CODESIGN_IDENTITY)),--requirements '=designated => identifier "$(BUNDLE_ID)"') --entitlements "$(ENTITLEMENTS)" "$(APP)"
	@echo "Built $(APP) signed with $(if $(filter -,$(CODESIGN_IDENTITY)),ad-hoc,$(CODESIGN_IDENTITY))"

install: app
	mkdir -p "$(INSTALL_DIR)"
	rm -rf "$(INSTALL_DIR)/$(APP_NAME).app"
	cp -R "$(APP)" "$(INSTALL_DIR)/$(APP_NAME).app"
	@echo "Installed to $(INSTALL_DIR)/$(APP_NAME).app"

run: app
	open "$(APP)"

# Debug runs launch through LaunchServices so tccd attributes permission prompts
# to the debug bundle id, not the terminal or agent that spawned the process.
debug-app:
	swift build
	$(call assemble_bundle,$(DEBUG_APP),$(DEBUG_BINARY),$(DEBUG_BIN_PATH),$(DEBUG_BUNDLE_ID),-)
	plutil -replace CFBundleIdentifier -string "$(DEBUG_BUNDLE_ID)" "$(DEBUG_APP)/Contents/Info.plist"
	plutil -replace CFBundleName -string "Palette Debug" "$(DEBUG_APP)/Contents/Info.plist"
	plutil -replace CFBundleDisplayName -string "Palette Debug" "$(DEBUG_APP)/Contents/Info.plist"
	codesign --force --sign - --requirements '=designated => identifier "$(DEBUG_BUNDLE_ID)"' "$(DEBUG_APP)"
	@echo "Built $(DEBUG_APP)"
	open "$(DEBUG_APP)"

debug: debug-app

layout-check:
	nice -n 10 taskpolicy -b Scripts/layout-check.sh

e2e:
	nice -n 10 taskpolicy -b Scripts/e2e.sh

e2e-live:
	nice -n 10 taskpolicy -b Scripts/e2e-live.sh

e2e-scale:
	nice -n 10 taskpolicy -b Scripts/e2e-scale.sh

test:
	nice -n 10 taskpolicy -b swift test

specs:
	openspec validate --all --strict

release-check:
	nice -n 10 taskpolicy -b Scripts/release-check.sh

clean:
	swift package clean
	rm -rf "$(BUILD_DIR)"
