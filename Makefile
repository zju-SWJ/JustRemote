.PHONY: bundle debug-bundle dmg icons macos test run run-mock ios-build ios-test ios-open clean

PORT ?= 9876
TOKEN ?= devtoken
IOS_PROJECT := ios/JustRemoteiOS.xcodeproj
IOS_SCHEME := JustRemoteiOS
# Generic Simulator destination for compilation; standard simulator for tests.
# Override for specific hardware simulators, e.g.:
#   make ios-test IOS_DEST="platform=iOS Simulator,name=iPhone Duo"
IOS_BUILD_DEST ?= generic/platform=iOS Simulator
IOS_DEST ?= platform=iOS Simulator,name=iPhone Air

bundle:
	./scripts/bundle-app.sh

debug-bundle:
	./scripts/bundle-app.sh --debug

dmg:
	./scripts/release-dmg.sh

icons:
	./scripts/bundle-app.sh --icons-only

macos:
	@cd macos && swift build -c release

test:
	@cd macos && swift test

run: bundle
	open dist/JustRemote.app

run-mock:
	@cd macos && swift build -c debug
	@BIN="$$(ls macos/.build/debug/JustRemote macos/.build/arm64-apple-macosx/debug/JustRemote 2>/dev/null | head -n 1)"; \
	echo "Starting headless mock server on port $(PORT) (token=$(TOKEN))"; \
	"$$BIN" --headless --mock --port "$(PORT)" --token "$(TOKEN)"

ios-build:
	xcodebuild build \
		-project "$(IOS_PROJECT)" \
		-scheme "$(IOS_SCHEME)" \
		-destination "$(IOS_BUILD_DEST)" \
		CODE_SIGNING_ALLOWED=NO

ios-test:
	xcodebuild test \
		-project "$(IOS_PROJECT)" \
		-scheme "$(IOS_SCHEME)" \
		-destination "$(IOS_DEST)"

ios-open:
	open "$(IOS_PROJECT)"

clean:
	rm -rf dist macos/.build ios/build
