.DEFAULT_GOAL := verify

.PHONY: verify test

# There is no device-transport preparation step any more: the pairing transport is
# first-party Swift inside the app target (KlyxSign/Services/DeviceTransport), so a
# clean checkout plus `xcodegen generate` builds for iphoneos and the simulator
# alike. Nothing to fetch, nothing to compile offline, no toolchain to install.

# Preparation is only reproducible if it leaves a clean checkout unchanged.
verify:
	@if [ -n "$$(git status --porcelain)" ]; then echo 'verify requires a clean working tree'; git status --short; exit 1; fi
	python3 Tools/klyx-arch-check.py
	python3 Tools/klyx-vault-vector.py
	python3 Tools/test-bootstrap.py
	python3 Tools/test-idev-link.py
	python3 Tools/test-transport-abi.py
	python3 Tools/render-icon.py --check
	./Tools/klyx-prepare.sh
	@if [ -n "$$(git status --porcelain)" ]; then echo 'prepare changed the working tree'; git status --short; exit 1; fi

# The same xcodebuild test the CI job runs (Debug, iOS Simulator, signed locally for Keychain access), so a
# local `make test` predicts the pipeline instead of describing a different one.
# Needs Xcode + xcodegen on a Mac; run `./Tools/klyx-prepare.sh && xcodegen generate`
# first if KlyxSign.xcodeproj is not built yet.
test:
	./Tools/klyx-prepare.sh
	xcodegen generate
	xcodebuild \
		-project KlyxSign.xcodeproj \
		-scheme KlyxSign \
		-configuration Debug \
		-destination 'platform=iOS Simulator,name=iPhone 16,OS=latest' \
		-derivedDataPath build-test \
		CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES CODE_SIGN_IDENTITY="-" \
		test
