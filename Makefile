BINARY_NAME = stenografista
BROWSER_HOST_NAME = stenografista-browser-host
APP_NAME = Stenografista
BUNDLE_ID = com.pantafive.stenografista
BUILD_DIR = .build/release
DEBUG_BUILD_DIR = .build/debug
BINARY = $(BUILD_DIR)/StenografistaApp
BROWSER_HOST = $(BUILD_DIR)/StenografistaBrowserHost
APP_BUNDLE = $(APP_NAME).app
INSTALL_DIR = /usr/local/bin
LAUNCH_AGENT_DIR = $(HOME)/Library/LaunchAgents
VERSION = $(shell /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
DMG_NAME = $(APP_NAME).dmg
MCP_HELPER = stenografista-mcp
MCPB_DIR = .build/mcpb
MCPB = $(APP_NAME).mcpb
BUNDLE_VERSION = $(if $(APP_VERSION),$(APP_VERSION),0.0.0)

MLX_METAL_DIR = .build/checkouts/mlx-swift/Source/Cmlx/mlx-generated/metal
MLX_METALLIB = mlx.metallib

SPARKLE_FW = .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework
SPARKLE_BIN = .build/artifacts/sparkle/Sparkle/bin
APPCAST_DIR = .build/appcast
APPCAST_URL_PREFIX = https://github.com/pantafive/stenografista/releases/download/$(DMG_VERSION)/

.PHONY: all build test bundle sign mcpb notarize install uninstall clean dmg release update metallib inject-version restore-version diag asan appcast doctor render-shots render-shots-app help

all: help

help:
	@echo "Stenografista — macOS call recorder"
	@echo ""
	@echo "  Build & Run"
	@echo "    make sign          Build release, bundle .app, code-sign"
	@echo "    make build         Build release binary (no bundle/sign)"
	@echo "    make dmg           Build signed .app + create DMG installer"
	@echo "    make test          Build and run tests (Swift Testing)"
	@echo "    make test-all      Run all tests including slow ones (SLOW_TESTS=1)"
	@echo "    make clean         Remove build artifacts, bundles, DMGs"
	@echo ""
	@echo "  Install & Release"
	@echo "    make install       Install to /Applications + LaunchAgent"
	@echo "    make uninstall     Remove app + LaunchAgent"
	@echo "    make release       Notarize app + DMG for public distribution"
	@echo "    make appcast       Generate appcast.xml from notarized DMG (after release)"
	@echo ""
	@echo "  Diagnostics"
	@echo "    make diag          Run signed binary with malloc diagnostics"
	@echo "    make asan          Debug build with Address Sanitizer, then run"
	@echo ""
	@echo "  Maintenance"
	@echo "    make update        Pull latest SPM dependencies (swift package update)"
	@echo "    make metallib      Compile MLX Metal shaders"
	@echo "    make doctor        Verify toolchain + release credentials"
	@echo "    make render-shots DEMO_DATA=dir OUT=dir  Render UI screenshots from demo recordings"
	@echo ""
	@echo "  Versioned build:     APP_VERSION=1.2.3 make sign"

SPM_FLAGS = --disable-automatic-resolution
SPM_FLAGS += -Xlinker -platform_version -Xlinker macos -Xlinker 14.2 -Xlinker $(shell xcrun --show-sdk-version)

VERSION_FILE = Sources/Stenografista/Version.swift

inject-version:
	@GIT_BRANCH=$$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown"); \
	GIT_COMMIT=$$(git rev-parse --short HEAD 2>/dev/null || echo "unknown"); \
	GIT_DIRTY=$$(git diff --quiet 2>/dev/null && echo "" || echo "+"); \
	if [ -n "$(APP_VERSION)" ] && ! echo "$(APP_VERSION)" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$$'; then \
		echo "APP_VERSION must be X.Y.Z" >&2; exit 1; \
	fi; \
	echo "public let appVersion = \"$(if $(APP_VERSION),$(APP_VERSION),dev)\"" > $(VERSION_FILE); \
	echo "public let buildInfo = \"$$GIT_BRANCH@$$GIT_COMMIT$$GIT_DIRTY\"" >> $(VERSION_FILE)
ifdef APP_VERSION
	@echo "Injecting version: $(APP_VERSION)"
endif

restore-version:
	@git checkout -- $(VERSION_FILE) 2>/dev/null || true

build: inject-version
	swift build -c release $(SPM_FLAGS) || { $(MAKE) restore-version; exit 1; }
	@$(MAKE) restore-version
	@$(MAKE) metallib BUILD_DEST=$(BUILD_DIR)

doctor:
	@ok=1; \
	xcrun metal --version >/dev/null 2>&1 && echo "  ok  Metal toolchain" \
		|| { echo "FAIL  Metal toolchain — xcodebuild -downloadComponent MetalToolchain"; ok=0; }; \
	xcrun --find actool >/dev/null 2>&1 && echo "  ok  Asset catalog compiler" \
		|| { echo "FAIL  Asset catalog compiler — install Xcode and run xcode-select -s /Applications/Xcode.app"; ok=0; }; \
	security find-identity -v -p codesigning 2>/dev/null | grep -q 7T47AFG34U && echo "  ok  Developer ID identity" \
		|| { echo "FAIL  Developer ID identity (7T47AFG34U) missing from keychain"; ok=0; }; \
	xcrun notarytool history --keychain-profile Stenografista-Notarize >/dev/null 2>&1 && echo "  ok  notary profile" \
		|| { echo "FAIL  notary profile Stenografista-Notarize"; ok=0; }; \
	if [ -x "$(SPARKLE_BIN)/generate_keys" ]; then \
		[ "$$($(SPARKLE_BIN)/generate_keys -p 2>/dev/null)" = "43pDxArajgalleP6zQFsVIBMaL7OggGYJuIgiQPMvtk=" ] && echo "  ok  Sparkle EdDSA key" \
			|| { echo "FAIL  Sparkle EdDSA key missing/mismatched"; ok=0; }; \
	else \
		echo "skip  Sparkle key (run make build once to fetch Sparkle artifacts)"; \
	fi; \
	[ $$ok -eq 1 ] || { echo "doctor: FAILURES above"; exit 1; }

metallib:
	@set -e; if [ -d "$(MLX_METAL_DIR)" ]; then \
		BUILD_DEST=$${BUILD_DEST:-$(DEBUG_BUILD_DIR)}; \
		if [ ! -f "$$BUILD_DEST/$(MLX_METALLIB)" ] || \
		   [ "$$(find $(MLX_METAL_DIR) -name '*.metal' -newer "$$BUILD_DEST/$(MLX_METALLIB)" 2>/dev/null)" ]; then \
			xcrun metal --version >/dev/null 2>&1 || { \
				echo "ERROR: Metal compiler unavailable (Xcode ships it as a separate component)."; \
				echo "Fix: xcodebuild -downloadComponent MetalToolchain"; exit 1; }; \
			echo "Compiling MLX Metal shaders..."; \
			rm -rf /tmp/mlx_air && mkdir -p /tmp/mlx_air; \
			for f in $$(find $(MLX_METAL_DIR) -name '*.metal' -type f); do \
				xcrun metal -c -target air64-apple-macos14.2 -I $(MLX_METAL_DIR) "$$f" \
					-o "/tmp/mlx_air/$$(basename $$f .metal).air"; \
			done; \
			xcrun metallib -o "$$BUILD_DEST/$(MLX_METALLIB)" /tmp/mlx_air/*.air; \
			rm -rf /tmp/mlx_air; \
			echo "Metal shaders compiled: $$BUILD_DEST/$(MLX_METALLIB)"; \
		fi \
	fi

test:
	@rm -f $(DEBUG_BUILD_DIR)/*.xctest/Contents/MacOS/$(MLX_METALLIB)
	swift build --build-tests $(SPM_FLAGS)
	@$(MAKE) metallib BUILD_DEST=$(DEBUG_BUILD_DIR)
	@for TEST_BUNDLE in $(DEBUG_BUILD_DIR)/*.xctest/Contents/MacOS; do \
		if [ -f "$(DEBUG_BUILD_DIR)/$(MLX_METALLIB)" ] && [ -d "$$TEST_BUNDLE" ]; then \
			cp "$(DEBUG_BUILD_DIR)/$(MLX_METALLIB)" "$$TEST_BUNDLE/"; \
		fi; \
	done
	swift test --skip-build --no-parallel

test-all:
	SLOW_TESTS=1 $(MAKE) test

bundle: build
	@echo "Updating app bundle..."
	@mkdir -p $(APP_BUNDLE)/Contents/MacOS
	@mkdir -p $(APP_BUNDLE)/Contents/Resources
	@rsync -c $(BINARY) $(APP_BUNDLE)/Contents/MacOS/$(BINARY_NAME) && strip -x $(APP_BUNDLE)/Contents/MacOS/$(BINARY_NAME)
	@rsync -c $(BROWSER_HOST) $(APP_BUNDLE)/Contents/MacOS/$(BROWSER_HOST_NAME) && strip -x $(APP_BUNDLE)/Contents/MacOS/$(BROWSER_HOST_NAME)
	@if [ -f "$(BUILD_DIR)/$(MLX_METALLIB)" ]; then \
		rsync -c $(BUILD_DIR)/$(MLX_METALLIB) $(APP_BUNDLE)/Contents/MacOS/$(MLX_METALLIB); \
	fi
	@rsync -c Resources/Info.plist $(APP_BUNDLE)/Contents/
	@/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(BUNDLE_VERSION)" \
		-c "Set :CFBundleVersion $(BUNDLE_VERSION)" $(APP_BUNDLE)/Contents/Info.plist
	@rsync -c Resources/entitlements.plist $(APP_BUNDLE)/Contents/Resources/
	@if [ -f "Resources/AppIcon.icns" ]; then \
		rsync -c Resources/AppIcon.icns $(APP_BUNDLE)/Contents/Resources/AppIcon.icns; \
	fi
	@for f in Resources/statusbar-icon*.png Resources/brand-mark*.png; do \
		[ -f "$$f" ] && rsync -c "$$f" "$(APP_BUNDLE)/Contents/Resources/$$(basename $$f)"; \
	done
	@xcrun actool Resources/Assets.xcassets --compile $(APP_BUNDLE)/Contents/Resources --platform macosx \
		--minimum-deployment-target 14.2 --accent-color AccentColor \
		--output-partial-info-plist .build/assets-info.plist --errors --warnings >/dev/null
	@mkdir -p $(APP_BUNDLE)/Contents/Frameworks
	@rsync -a --delete $(SPARKLE_FW)/ $(APP_BUNDLE)/Contents/Frameworks/Sparkle.framework/
	@xcrun swift-stdlib-tool --copy --platform macosx \
		--scan-executable $(APP_BUNDLE)/Contents/MacOS/$(BINARY_NAME) \
		--scan-folder $(APP_BUNDLE)/Contents/Frameworks \
		--destination $(APP_BUNDLE)/Contents/Frameworks
	@install_name_tool -add_rpath @executable_path/../Frameworks \
		$(APP_BUNDLE)/Contents/MacOS/$(BINARY_NAME) 2>/dev/null || true
	@echo "Bundle updated: $(APP_BUNDLE)"

DEVID_IDENTITY := $(shell security find-identity -v -p codesigning | grep "Developer ID Application" | head -1 | sed -n 's/.*"\(.*\)".*/\1/p')
SIGN_IDENTITY := $(or $(DEVID_IDENTITY),$(shell security find-identity -v -p codesigning | head -1 | sed -n 's/.*"\(.*\)".*/\1/p'))
NOTARIZE_PROFILE = Stenografista-Notarize

sign: bundle
	@/usr/libexec/PlistBuddy -c "Print :LSEnvironment:MallocLargeCache" $(APP_BUNDLE)/Contents/Info.plist | grep -qx 0 \
		|| { echo "ERROR: Info.plist must set MallocLargeCache=0, or an idle app keeps the memory of its last job"; exit 1; }
	@if [ "$(APP_BUNDLE)/Contents/MacOS/$(BINARY_NAME)" -nt "$(APP_BUNDLE)/Contents/_CodeSignature/CodeResources" ] 2>/dev/null \
	   || [ "$(APP_BUNDLE)/Contents/MacOS/$(BROWSER_HOST_NAME)" -nt "$(APP_BUNDLE)/Contents/_CodeSignature/CodeResources" ] 2>/dev/null \
	   || [ ! -f "$(APP_BUNDLE)/Contents/_CodeSignature/CodeResources" ]; then \
		if [ -n "$(SIGN_IDENTITY)" ]; then \
			echo "Signing with: $(SIGN_IDENTITY)"; \
			codesign -s "$(SIGN_IDENTITY)" --force --deep \
				--options runtime \
				--entitlements Resources/entitlements.plist \
				--timestamp \
				$(APP_BUNDLE); \
		else \
			echo "No signing identity found, using ad-hoc"; \
			codesign -s - --force --deep \
				--entitlements Resources/entitlements.plist \
				$(APP_BUNDLE); \
		fi; \
		$(MAKE) mcpb; \
		echo "Signed: $(APP_BUNDLE)"; \
	else \
		echo "Signature up to date: $(APP_BUNDLE)"; \
	fi

MCPB_SIGN = codesign -s "$(or $(SIGN_IDENTITY),-)" --force $(if $(SIGN_IDENTITY),--options runtime --timestamp)

mcpb:
	@test -x $(APP_BUNDLE)/Contents/MacOS/$(BINARY_NAME) || { echo "Run make bundle first"; exit 1; }
	@mkdir -p $(APP_BUNDLE)/Contents/Helpers
	@rsync -c $(BUILD_DIR)/$(MCP_HELPER) $(APP_BUNDLE)/Contents/Helpers/$(MCP_HELPER)
	@strip -x $(APP_BUNDLE)/Contents/Helpers/$(MCP_HELPER)
	@rm -rf $(MCPB_DIR)
	@$(APP_BUNDLE)/Contents/MacOS/$(BINARY_NAME) --write-mcpb-files $(MCPB_DIR)
	@rsync -c $(MCPB_DIR)/server/mcp-tools.json $(APP_BUNDLE)/Contents/Resources/mcp-tools.json
	@sips -s format png -Z 512 Resources/AppIcon.icns --out $(MCPB_DIR)/icon.png >/dev/null
	@$(MCPB_SIGN) -i $(BUNDLE_ID).mcp $(APP_BUNDLE)/Contents/Helpers/$(MCP_HELPER)
	@rsync -c $(APP_BUNDLE)/Contents/Helpers/$(MCP_HELPER) $(MCPB_DIR)/server/$(MCP_HELPER)
	@rm -f $(MCPB)
	@cd $(MCPB_DIR) && zip -qrX ../../$(MCPB) manifest.json icon.png server
	@rsync -c $(MCPB) $(APP_BUNDLE)/Contents/Resources/$(MCPB)
	@$(MCPB_SIGN) --entitlements Resources/entitlements.plist $(APP_BUNDLE)
	@codesign --verify --deep --strict $(APP_BUNDLE)
	@echo "Claude Desktop extension: $(MCPB)"

notarize: sign
	@echo "Submitting for notarization..."
	@ditto -c -k --keepParent $(APP_BUNDLE) $(APP_BUNDLE).zip
	@xcrun notarytool submit $(APP_BUNDLE).zip \
		--keychain-profile "$(NOTARIZE_PROFILE)" \
		--wait
	@rm -f $(APP_BUNDLE).zip
	@echo "Stapling notarization ticket..."
	@xcrun stapler staple $(APP_BUNDLE)
	@echo "Notarized: $(APP_BUNDLE)"

install: sign
	@echo "Installing app bundle to /Applications..."
	@launchctl bootout gui/$$(id -u) $(LAUNCH_AGENT_DIR)/$(BUNDLE_ID).plist 2>/dev/null || true
	@rm -f $(LAUNCH_AGENT_DIR)/$(BUNDLE_ID).plist
	@pkill -f '$(APP_BUNDLE)/Contents/MacOS/$(BINARY_NAME)( |$$)' 2>/dev/null || true
	@while pgrep -qf '$(APP_BUNDLE)/Contents/MacOS/$(BINARY_NAME)( |$$)' 2>/dev/null; do sleep 0.2; done
	rm -rf /Applications/$(APP_BUNDLE)
	cp -R $(APP_BUNDLE) /Applications/$(APP_BUNDLE)
	@echo "Installed: /Applications/$(APP_BUNDLE)"
	@open /Applications/$(APP_BUNDLE)

uninstall:
	@echo "Removing app bundle..."
	@launchctl bootout gui/$$(id -u) $(LAUNCH_AGENT_DIR)/$(BUNDLE_ID).plist 2>/dev/null || true
	@rm -f $(LAUNCH_AGENT_DIR)/$(BUNDLE_ID).plist
	rm -rf /Applications/$(APP_BUNDLE)
	@echo "Uninstalled."

DMG_VERSION = $(if $(APP_VERSION),v$(APP_VERSION),v$(VERSION))

dmg: sign
	@echo "Creating DMG from signed bundle..."
	./Scripts/create-dmg.sh $(APP_BUNDLE) $(DMG_NAME) "$(APP_NAME)" "$(DMG_VERSION)"
	@echo ""
	@echo "$(DMG_NAME) ready for local testing."

release: notarize
	@echo "Creating DMG installer..."
	./Scripts/create-dmg.sh $(APP_BUNDLE) $(DMG_NAME) "$(APP_NAME)" "$(DMG_VERSION)"
	@test -n "$(DEVID_IDENTITY)" || { echo "A Developer ID Application identity is required"; exit 1; }
	codesign -s "$(DEVID_IDENTITY)" --timestamp $(DMG_NAME)
	@echo "Notarizing DMG..."
	@xcrun notarytool submit $(DMG_NAME) \
		--keychain-profile "$(NOTARIZE_PROFILE)" \
		--wait
	@echo "Stapling notarization ticket to DMG..."
	@xcrun stapler staple $(DMG_NAME)
	@echo ""
	@echo "Send $(DMG_NAME) — notarized, no Gatekeeper warnings."

appcast:
	@echo "Generating appcast from $(DMG_NAME)..."
	@rm -rf $(APPCAST_DIR)
	@mkdir -p $(APPCAST_DIR)
	@cp $(DMG_NAME) $(APPCAST_DIR)/
	$(SPARKLE_BIN)/generate_appcast $(APPCAST_DIR) \
		--download-url-prefix "$(APPCAST_URL_PREFIX)"
	@echo "Appcast generated: $(APPCAST_DIR)/appcast.xml"
	@echo ""
	@echo "Attach to the release:"
	@echo "  gh release upload $(DMG_VERSION) $(DMG_NAME) $(APPCAST_DIR)/appcast.xml --clobber"

update:
	swift package update

clean:
	swift package clean
	rm -rf $(APP_BUNDLE) *.dmg .build/dmg-* .build/dmg-background.png

diag: sign
	@echo "Running with malloc diagnostics (MallocGuardEdges + MallocScribble)..."
	@echo "This will be SLOW. Reproduce the crash and check the stack trace."
	MallocGuardEdges=1 MallocScribble=1 MallocStackLogging=lite \
		Stenografista.app/Contents/MacOS/stenografista

asan:
	@echo "Building with Address Sanitizer..."
	swift build -c debug -Xswiftc -sanitize=address -Xcc -fsanitize=address -Xcxx -fsanitize=address $(SPM_FLAGS)
	@$(MAKE) metallib BUILD_DEST=$(DEBUG_BUILD_DIR)
	@echo "Running with ASan enabled..."
	$(DEBUG_BUILD_DIR)/StenografistaApp

RENDER_APP = .build/RenderShots.app

render-shots-app:
	swift build $(SPM_FLAGS) --product StenografistaApp
	@rm -rf $(RENDER_APP)
	@mkdir -p $(RENDER_APP)/Contents/MacOS
	@cp $(DEBUG_BUILD_DIR)/StenografistaApp $(RENDER_APP)/Contents/MacOS/$(BINARY_NAME)
	@cp -R $(DEBUG_BUILD_DIR)/Sparkle.framework $(RENDER_APP)/Contents/MacOS/
	@cp Resources/Info.plist $(RENDER_APP)/Contents/
	@mkdir -p $(RENDER_APP)/Contents/Resources
	@xcrun actool Resources/Assets.xcassets --compile $(RENDER_APP)/Contents/Resources --platform macosx \
		--minimum-deployment-target 14.2 --accent-color AccentColor \
		--output-partial-info-plist .build/assets-info.plist --errors --warnings >/dev/null
	@/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $(BUNDLE_ID).render-shots" -c "Delete :CFBundleDocumentTypes" \
		-c "Set :CFBundleName Stenografista Shots" $(RENDER_APP)/Contents/Info.plist
	@codesign -s "$(or $(SIGN_IDENTITY),-)" --force --deep $(RENDER_APP)

render-shots: render-shots-app
	@test -n "$(DEMO_DATA)" -a -n "$(OUT)" || { echo "usage: make render-shots DEMO_DATA=dir OUT=dir"; exit 1; }
	@mkdir -p "$(OUT)"
	@rm -f "$(OUT)"/shot-*.png
	@: > .build/render-shots.log
	@for theme in dark light; do \
		suffix=$$([ $$theme = light ] && echo -light); \
		for attempt in 1 2 3; do \
			$(RENDER_APP)/Contents/MacOS/$(BINARY_NAME) --render-shots "$(abspath $(DEMO_DATA))" "$(abspath $(OUT))" $$theme \
				>>.build/render-shots.log 2>&1; \
			[ -f "$(OUT)/shot-prompt$$suffix.png" ] && break; \
		done; \
	done
	@test -f "$(OUT)/shot-prompt.png" -a -f "$(OUT)/shot-prompt-light.png" || { cat .build/render-shots.log; exit 1; }
