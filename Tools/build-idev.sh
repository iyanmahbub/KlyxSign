#!/bin/sh
# Xcode build phase. Cargo is the build system for the staticlib; Xcode links it.
set -eu
case "$PLATFORM_NAME" in
  iphonesimulator) exit 0 ;;
  iphoneos) ;;
  *) echo "error: Unsupported KlyxIdev platform: $PLATFORM_NAME" >&2; exit 1 ;;
esac
cd "$SRCROOT"
export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"
if ! command -v cargo >/dev/null; then
  echo 'error: Install Rust via rustup and run make prepare-device before building for iPhone.' >&2
  exit 1
fi
# The network step (make prepare-device) is explicit, outside Xcode. A missing
# dependency must fail the device build, not silently produce a simulator stub.
exec cargo build --manifest-path Engines/KlyxIdev/Cargo.toml --frozen \
  --target aarch64-apple-ios --release --target-dir "$TARGET_TEMP_DIR/idev"
