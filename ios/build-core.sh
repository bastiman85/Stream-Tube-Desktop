#!/bin/zsh
# Builds the Rust core (ios/core) for the iOS simulator and devices and
# packs both into ios/build/StreamTubeCore.xcframework for the Xcode project.
set -euo pipefail

HERE="${0:A:h}"
CORE="$HERE/core"
OUT="$HERE/build"
TARGET_DIR="${CARGO_TARGET_DIR:-$CORE/target}"

[[ -f "$HOME/.cargo/env" ]] && . "$HOME/.cargo/env"
export IPHONEOS_DEPLOYMENT_TARGET=17.0

for t in aarch64-apple-ios-sim aarch64-apple-ios; do
    cargo build --release --manifest-path "$CORE/Cargo.toml" --target "$t" --target-dir "$TARGET_DIR"
done

rm -rf "$OUT/StreamTubeCore.xcframework"
mkdir -p "$OUT"
xcodebuild -create-xcframework \
    -library "$TARGET_DIR/aarch64-apple-ios-sim/release/libstreamtube_ios_core.a" -headers "$CORE/include" \
    -library "$TARGET_DIR/aarch64-apple-ios/release/libstreamtube_ios_core.a" -headers "$CORE/include" \
    -output "$OUT/StreamTubeCore.xcframework" >/dev/null
echo "$OUT/StreamTubeCore.xcframework"
