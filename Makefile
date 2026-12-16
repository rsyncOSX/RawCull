#  sudo ditto "build/RawCull.app" "/Applications/RawCull.app"
APP = RawCull
BUNDLE_ID = no.blogspot.$(APP)
# The app target's version, from Xcode. Other targets (tests) have their own
# MARKETING_VERSION, so grepping project.pbxproj picks the wrong one. Looked up
# once, only when a target uses it, because -showBuildSettings takes ~2 s.
MARKETING_VERSION = $(eval MARKETING_VERSION := $(shell xcodebuild -showBuildSettings -project RawCull.xcodeproj -scheme $(APP) -configuration Release 2>/dev/null | awk '/^ +MARKETING_VERSION = / {print $$3; exit}'))$(MARKETING_VERSION)
# The app target's build number (CURRENT_PROJECT_VERSION), looked up the same way.
APP_BUILD_NUMBER = $(eval APP_BUILD_NUMBER := $(shell xcodebuild -showBuildSettings -project RawCull.xcodeproj -scheme $(APP) -configuration Release 2>/dev/null | awk '/^ +CURRENT_PROJECT_VERSION = / {print $$3; exit}'))$(APP_BUILD_NUMBER)
# One tag per build, because several builds can share a MARKETING_VERSION: v3.5.4-481.
RELEASE_TAG = v$(MARKETING_VERSION)-$(APP_BUILD_NUMBER)
BUILD_PATH = $(PWD)/build
APP_PATH = "$(BUILD_PATH)/$(APP).app"
ZIP_PATH = "$(BUILD_PATH)/$(APP).$(MARKETING_VERSION).zip"
DMG_PATH = $(PWD)/$(APP).$(MARKETING_VERSION).dmg
DMG_SHA256_PATH = $(DMG_PATH).sha256
MODEL_DOWNLOADER_PATH = $(BUILD_PATH)/$(APP).app/Contents/Extensions/RawCullModelDownloader.appex
TEST_DESTINATION = platform=macOS
XCODE_TEST_FLAGS = -project RawCull.xcodeproj -scheme $(APP) -destination '$(TEST_DESTINATION)' -onlyUsePackageVersionsFromResolvedFile
XCODE_RELEASE_FLAGS = -project RawCull.xcodeproj -scheme $(APP) -destination 'platform=macOS,arch=arm64' -configuration Release -onlyUsePackageVersionsFromResolvedFile
XCODE_APP_STORE_FLAGS = -project RawCull.xcodeproj -scheme $(APP) -destination 'platform=macOS,arch=arm64' -configuration AppStore -onlyUsePackageVersionsFromResolvedFile
SMOKE_TEST_MANIFEST = TestManifests/SmokeTests.txt
PERFORMANCE_TEST_MANIFEST = TestManifests/PerformanceTests.txt
SMOKE_ENUMERATION := $(shell mktemp -u /tmp/rawcull-smoke-enumeration.XXXXXX)
PERFORMANCE_ENUMERATION := $(shell mktemp -u /tmp/rawcull-performance-enumeration.XXXXXX)
TEST_ENUMERATION_VERIFIER = /tmp/rawcull-verify-test-enumeration
TEST_ENUMERATION_MODULE_CACHE = /tmp/rawcull-test-enumeration-module-cache
SMOKE_EXPECTED_TESTS = 409
PERFORMANCE_EXPECTED_TESTS = 2

# Default target is release build
build: clean archive sign-app notarize staple prepare-dmg hash-dmg open

# Debug build - skips notarization and signing
debug: clean archive-debug open-debug

# Test targets
PYTHON ?= python3

.PHONY: test-scripts
test-scripts:
	$(PYTHON) -B -m unittest discover -s Scripts -p 'Test*.py' -v

.PHONY: test-mcp test-mcp-release
test-mcp:
	swift test --package-path Tools/RawCullMCP

test-mcp-release: test-mcp
	sh Scripts/TestMCPRelease.sh

build-test-enumeration-verifier:
	xcrun swiftc -module-cache-path $(TEST_ENUMERATION_MODULE_CACHE) \
		Scripts/VerifyTestEnumeration.swift -o $(TEST_ENUMERATION_VERIFIER)

verify-smoke-manifest: build-test-enumeration-verifier
	xcodebuild test $(XCODE_TEST_FLAGS) -testPlan Smoke \
		-enumerate-tests \
		-test-enumeration-style flat \
		-test-enumeration-format json \
		-test-enumeration-output-path $(SMOKE_ENUMERATION) \
		-only-testing @$(SMOKE_TEST_MANIFEST)
	$(TEST_ENUMERATION_VERIFIER) $(SMOKE_ENUMERATION) $(SMOKE_EXPECTED_TESTS)

test-smoke: verify-smoke-manifest
	xcodebuild test $(XCODE_TEST_FLAGS) -testPlan Smoke -enableCodeCoverage NO \
		-only-testing @$(SMOKE_TEST_MANIFEST)

# Copies the app version and build number from the Xcode project into README.md.
sync-readme-version:
	./Scripts/SyncReadmeVersion.sh

test-full: sync-readme-version
	xcodebuild test $(XCODE_TEST_FLAGS) -testPlan RawCull -enableThreadSanitizer YES \
		-parallel-testing-enabled NO

verify-performance-manifest: build-test-enumeration-verifier
	xcodebuild test $(XCODE_TEST_FLAGS) -testPlan Performance \
		-enumerate-tests \
		-test-enumeration-style flat \
		-test-enumeration-format json \
		-test-enumeration-output-path $(PERFORMANCE_ENUMERATION) \
		-only-testing @$(PERFORMANCE_TEST_MANIFEST)
	$(TEST_ENUMERATION_VERIFIER) $(PERFORMANCE_ENUMERATION) $(PERFORMANCE_EXPECTED_TESTS)

test-performance: verify-performance-manifest
	xcodebuild test $(XCODE_TEST_FLAGS) -testPlan Performance \
		-only-testing @$(PERFORMANCE_TEST_MANIFEST)

verify-ai-import-boundary:
	./Scripts/VerifyAIImportBoundary.sh

# SwiftLint analyzer rules (unused_declaration, unused_import) need a compiler log
# from a clean build. build-for-testing also compiles the test targets, so code used
# only by tests is not reported as unused. Uses its own DerivedData so it does not
# touch Xcode's cache.
ANALYZE_PATH = $(BUILD_PATH)/Analyze
ANALYZE_LOG = $(ANALYZE_PATH)/xcodebuild.log
.PHONY: analyze
analyze:
	@mkdir -p "$(ANALYZE_PATH)"
	@echo "Building for analysis (log: $(ANALYZE_LOG))..."
	@xcodebuild clean build-for-testing $(XCODE_TEST_FLAGS) -configuration Debug \
		-derivedDataPath "$(ANALYZE_PATH)/DerivedData" CODE_SIGNING_ALLOWED=NO \
		> "$(ANALYZE_LOG)" 2>&1 || (tail -20 "$(ANALYZE_LOG)"; echo "Build failed, see $(ANALYZE_LOG)"; exit 1)
	swiftlint analyze --compiler-log-path "$(ANALYZE_LOG)"

# All automated release checks from the README checklist, in order, fastest first.
# Run on a clean worktree at the release commit before `make build` or an upload.
.PHONY: release-check
release-check:
	$(MAKE) release-preflight
	$(MAKE) verify-ai-import-boundary
	$(MAKE) test-mcp-release
	$(MAKE) test-smoke
	@echo "✅ Release checks passed for $(MARKETING_VERSION)"

# --- MAIN WORKFLOW FUNCTIONS --- #
release-preflight:
	@test -z "$$(git status --porcelain)" || (echo "Release blocked: worktree is not clean"; exit 1)
	@test -n "$(MARKETING_VERSION)" || (echo "Release blocked: MARKETING_VERSION is empty"; exit 1)
	@test -n "$(APP_BUILD_NUMBER)" || (echo "Release blocked: CURRENT_PROJECT_VERSION is empty"; exit 1)
	@TAG_COMMIT=$$(git rev-parse --verify --quiet "refs/tags/$(RELEASE_TAG)^{commit}" || true); \
		if test -z "$$TAG_COMMIT"; then \
			echo "Release blocked: no $(RELEASE_TAG) tag. Tag the release commit first: git tag -a $(RELEASE_TAG) -m \"RawCull $(MARKETING_VERSION) ($(APP_BUILD_NUMBER))\""; \
			exit 1; \
		fi; \
		if test "$$TAG_COMMIT" != "$$(git rev-parse HEAD)"; then \
			echo "Release blocked: the $(RELEASE_TAG) tag does not point to this release candidate (HEAD)"; \
			exit 1; \
		fi
	@python3 Scripts/VerifyModelProvenance.py

verify-model-provenance:
	@python3 Scripts/VerifyModelProvenance.py

archive: clean
	osascript -e 'display notification "Exporting application archive..." with title "Build the RawCull"'
	echo "Exporting application archive (RELEASE)..."
	xcodebuild \
		$(XCODE_RELEASE_FLAGS) archive \
		-archivePath $(BUILD_PATH)/$(APP).xcarchive
	echo "Application built, starting the export archive..."
	xcodebuild -exportArchive \
		-exportOptionsPlist "exportOptions.plist" \
		-archivePath $(BUILD_PATH)/$(APP).xcarchive \
		-exportPath $(BUILD_PATH) \
		-allowProvisioningUpdates
	echo "Project archived successfully (RELEASE)"

archive-debug: clean
	osascript -e 'display notification "Building debug version..." with title "Build the RawCull"'
	echo "Building application (DEBUG)..."
	xcodebuild \
		-scheme $(APP) \
		-destination 'platform=OS X,arch=arm64' \
		-configuration Debug archive \
		-archivePath $(BUILD_PATH)/$(APP).xcarchive
	echo "Application built, starting the export archive..."
	xcodebuild -exportArchive \
		-exportOptionsPlist "exportOptionsDebug.plist" \
		-archivePath $(BUILD_PATH)/$(APP).xcarchive \
		-exportPath $(BUILD_PATH)
	echo "Debug build completed successfully"

.PHONY: upload-internal upload-app-store
upload-internal:
	./Scripts/release.sh internal

# The App Store upload uses the project's build number, so App Store Connect shows the
# same build as the release tag (v3.5.4-481). BUILD_NUMBER=N overrides it.
# upload-internal keeps Xcode-managed numbers, so its builds never take the release's number.
UPLOAD_BUILD_NUMBER = $(or $(BUILD_NUMBER),$(APP_BUILD_NUMBER))
upload-app-store:
	@test -n "$(UPLOAD_BUILD_NUMBER)" || (echo "Upload blocked: CURRENT_PROJECT_VERSION is empty"; exit 1)
	BUILD_NUMBER="$(UPLOAD_BUILD_NUMBER)" ./Scripts/release.sh appstore $(UPLOAD_ARGS)

archive-app-store: clean
	echo "Archiving Apple-hosted App Store build..."
	xcodebuild \
		$(XCODE_APP_STORE_FLAGS) archive \
		-archivePath $(BUILD_PATH)/$(APP)-AppStore.xcarchive
	xcodebuild -exportArchive \
		-exportOptionsPlist "exportOptionsAppStore.plist" \
		-archivePath $(BUILD_PATH)/$(APP)-AppStore.xcarchive \
		-exportPath $(BUILD_PATH)/AppStore \
		-allowProvisioningUpdates
	echo "App Store build exported to $(BUILD_PATH)/AppStore"

sign-app:
	osascript -e 'display notification "Verifying Developer ID signatures..." with title "Build the RawCull"'
	echo "Verifying exported Developer ID signatures..."
	@test -d "$(MODEL_DOWNLOADER_PATH)" || (echo "Missing model downloader extension: $(MODEL_DOWNLOADER_PATH)"; exit 1)
	@EXTENSION_SIGNATURE=$$(codesign -dv --verbose=4 "$(MODEL_DOWNLOADER_PATH)" 2>&1); \
		echo "$$EXTENSION_SIGNATURE"; \
		echo "$$EXTENSION_SIGNATURE" | grep -q "Authority=Developer ID Application:" || \
			(echo "RawCullModelDownloader is not signed with Developer ID Application"; exit 1); \
		echo "$$EXTENSION_SIGNATURE" | grep -q "Timestamp=" || \
			(echo "RawCullModelDownloader signature has no secure timestamp"; exit 1)
	codesign --verify --strict --verbose=4 "$(MODEL_DOWNLOADER_PATH)"
	codesign --verify --deep --strict --verbose=2 $(APP_PATH)
	@APP_SIGNATURE=$$(codesign -dv --verbose=4 $(APP_PATH) 2>&1); \
		echo "$$APP_SIGNATURE"; \
		echo "$$APP_SIGNATURE" | grep -q "Authority=Developer ID Application:" || \
			(echo "RawCull is not signed with Developer ID Application"; exit 1); \
		echo "$$APP_SIGNATURE" | grep -q "Timestamp=" || \
			(echo "RawCull signature has no secure timestamp"; exit 1)
	echo "Creating zip for notarization..."
	ditto -c -k --keepParent $(APP_PATH) $(ZIP_PATH)
	echo "Developer ID signatures verified successfully"

notarize:
	osascript -e 'display notification "Submitting app for notarization..." with title "Build the RawCull"'
	echo "Submitting app for notarization..."
	@RESULT=$$(xcrun notarytool submit --keychain-profile "RsyncUI" --wait $(ZIP_PATH) 2>&1); \
	echo "$$RESULT"; \
	if echo "$$RESULT" | grep -q "status: Accepted"; then \
		echo "✅ RawCull successfully notarized"; \
	else \
		echo "❌ Notarization failed!"; \
		SUBMISSION_ID=$$(echo "$$RESULT" | grep "id:" | head -1 | awk '{print $$2}'); \
		echo "Fetching detailed log for submission: $$SUBMISSION_ID"; \
		xcrun notarytool log "$$SUBMISSION_ID" --keychain-profile "RsyncUI"; \
		exit 1; \
	fi

staple:
	osascript -e 'display notification "Stapling the RawCull..." with title "Build the RawCull"'
	echo "Stapling notarization ticket to application..."
	xcrun stapler staple $(APP_PATH)
	echo "Verifying stapled application..."
	spctl -a -t exec -vvv $(APP_PATH)
	osascript -e 'display notification "RawCull successfully stapled" with title "Build the RawCull"'
	echo "✅ RawCull successfully stapled"

prepare-dmg:
	osascript -e 'display notification "Creating DMG..." with title "Build the RawCull"'
	echo "Creating DMG installer..."
	../create-dmg/create-dmg \
		--volname "RawCull ver $(MARKETING_VERSION)" \
		--background "./images/background.png" \
		--window-pos 200 120 \
		--window-size 500 320 \
		--icon-size 80 \
		--icon "RawCull.app" 125 175 \
		--hide-extension "RawCull.app" \
		--app-drop-link 375 175 \
		--no-internet-enable \
		--codesign 93M47F4H9T \
		"$(DMG_PATH)" \
		$(APP_PATH)
	echo "✅ DMG created successfully"
	@echo "Submitting DMG for notarization..."
	xcrun notarytool submit --keychain-profile "RsyncUI" --wait "$(DMG_PATH)"
	
	@echo "Stapling ticket to DMG..."
	xcrun stapler staple "$(DMG_PATH)"
	xcrun stapler validate "$(DMG_PATH)"
	hdiutil verify "$(DMG_PATH)"
	
	@echo "✅ DMG is now signed, notarized and stapled!"

hash-dmg:
	@echo "Writing final DMG SHA-256..."
	shasum -a 256 "$(DMG_PATH)" > "$(DMG_SHA256_PATH)"
	@cat "$(DMG_SHA256_PATH)"

verify-downloaded-dmg:
	@test -n "$(DOWNLOADED_DMG)" || (echo "Set DOWNLOADED_DMG to the downloaded DMG path"; exit 1)
	@test -f "$(DMG_SHA256_PATH)" || (echo "Missing $(DMG_SHA256_PATH)"; exit 1)
	@test -f "$(DOWNLOADED_DMG)" || (echo "Missing downloaded DMG: $(DOWNLOADED_DMG)"; exit 1)
	@EXPECTED=$$(awk '{print $$1}' "$(DMG_SHA256_PATH)"); \
	ACTUAL=$$(shasum -a 256 "$(DOWNLOADED_DMG)" | awk '{print $$1}'); \
	test "$$EXPECTED" = "$$ACTUAL" || (echo "Downloaded DMG SHA-256 mismatch"; exit 1); \
	echo "Downloaded DMG SHA-256 reproduced: $$ACTUAL"

# --- HELPERS --- #
clean:
	rm -rf $(BUILD_PATH)
	if [ -a "$(DMG_PATH)" ]; then rm "$(DMG_PATH)"; fi;
	if [ -a "$(DMG_SHA256_PATH)" ]; then rm "$(DMG_SHA256_PATH)"; fi;

check:
	xcrun notarytool log f62c4146-0758-4942-baac-9575190858b8 --keychain-profile "RsyncUI"

history:
	xcrun notarytool history --keychain-profile "RsyncUI"

check-cert:
	@echo "Available code signing certificates:"
	@security find-identity -v -p codesigning

open:
	osascript -e 'display notification "RawCull signed and ready for distribution" with title "Build the RawCull"'
	echo "Opening working folder..."
	open $(PWD)

open-debug:
	osascript -e 'display notification "RawCull debug build ready" with title "Build the RawCull"'
	echo "Opening working folder..."
	open $(PWD)
	echo "Debug build complete - app is at: $(APP_PATH)"

.PHONY: sync-readme-version verify-model-provenance build debug build-test-enumeration-verifier verify-smoke-manifest test-smoke test-full verify-performance-manifest test-performance verify-ai-import-boundary release-preflight archive archive-debug archive-app-store sign-app notarize staple prepare-dmg hash-dmg verify-downloaded-dmg clean check history check-cert open open-debug
