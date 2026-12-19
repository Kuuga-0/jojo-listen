#!/bin/bash
# Typechecks every JoJoKit + JoJoIOS Swift source file against the real
# iPhoneSimulator SDK (iOS 17 arm64) — verifying ALL `#if os(iOS)` code
# (UIKit haptics, AVAudioSession, MediaPlayer Now Playing / remote
# commands, SwiftUI views, the @main app entry, and the live
# `LiveJoJoCoreClient` over the UniFFI bindings) compiles cleanly with
# zero diagnostics, without needing an Xcode project.
#
# Swift `swiftc` invocations can't resolve cross-module `import`s inline, so
# the flow is four phases:
#   1. emit JoJoCoreBindings (the UniFFI-generated `JoJoCore.swift`) as an
#      iOS-simulator .swiftmodule, with the `JoJoCoreFFI` C module from the
#      xcframework's simulator slice made visible through its module map,
#   2. emit JoJoKit against it (a full semantic check of every core source
#      file, LiveJoJoCoreClient included),
#   3. emit JoJoIOSCore against both,
#   4. typecheck JoJoIOSApp (the `@main` entry) against all three.
#
# Prerequisite: `./scripts/build-apple-xcframework.sh --all-targets` has
# produced the xcframework (regenerated, never committed).
set -euo pipefail
cd "$(dirname "$0")/.."   # apple/JoJoIOS

DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
if [[ -z "$DEV_DIR" || ! -d "$DEV_DIR/Platforms/iPhoneSimulator.platform" ]]; then
  DEV_DIR="/Applications/Xcode.app/Contents/Developer"
fi
SIM_SDK="$DEV_DIR/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk"
TARGET=arm64-apple-ios17.0-simulator
TOOLCHAIN_PLUGINS="$DEV_DIR/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/plugins"
MODULES_DIR=.build/ios-modules
FFI_FRAMEWORK="../JoJoKit/Frameworks/JoJoCoreFFI.xcframework"
FFI_MODULEMAP="$FFI_FRAMEWORK/ios-arm64-simulator/Headers/module.modulemap"

if [[ ! -f "$FFI_MODULEMAP" ]]; then
  echo "error: $FFI_FRAMEWORK is missing (or has no simulator slice)." >&2
  echo "       Run: ./scripts/build-apple-xcframework.sh --all-targets" >&2
  exit 1
fi

mkdir -p "$MODULES_DIR"

echo "==> Phase 1: emitting JoJoCoreBindings for $TARGET"
swiftc -emit-module \
  -sdk "$SIM_SDK" \
  -target "$TARGET" \
  -parse-as-library \
  -module-name JoJoCoreBindings \
  -Xcc -fmodule-map-file="$FFI_MODULEMAP" \
  -plugin-path "$TOOLCHAIN_PLUGINS" \
  -o "$MODULES_DIR/JoJoCoreBindings.swiftmodule" \
  $(find ../JoJoKit/Sources/JoJoCoreBindings -name "*.swift")

echo "==> Phase 2: emitting JoJoKit against it (full semantic check)"
swiftc -emit-module \
  -sdk "$SIM_SDK" \
  -target "$TARGET" \
  -parse-as-library \
  -module-name JoJoKit \
  -I "$MODULES_DIR" \
  -Xcc -fmodule-map-file="$FFI_MODULEMAP" \
  -plugin-path "$TOOLCHAIN_PLUGINS" \
  -o "$MODULES_DIR/JoJoKit.swiftmodule" \
  $(find ../JoJoKit/Sources/JoJoKit -name "*.swift")

echo "==> Phase 3: emitting JoJoIOSCore against both"
swiftc -emit-module \
  -sdk "$SIM_SDK" \
  -target "$TARGET" \
  -parse-as-library \
  -module-name JoJoIOSCore \
  -I "$MODULES_DIR" \
  -Xcc -fmodule-map-file="$FFI_MODULEMAP" \
  -plugin-path "$TOOLCHAIN_PLUGINS" \
  -o "$MODULES_DIR/JoJoIOSCore.swiftmodule" \
  $(find Sources/JoJoIOSCore -name "*.swift")

echo "==> Phase 4: typechecking JoJoIOSApp for $TARGET"
swiftc -typecheck \
  -sdk "$SIM_SDK" \
  -target "$TARGET" \
  -parse-as-library \
  -I "$MODULES_DIR" \
  -Xcc -fmodule-map-file="$FFI_MODULEMAP" \
  -plugin-path "$TOOLCHAIN_PLUGINS" \
  $(find Sources/JoJoIOSApp -name "*.swift")

echo "==> iOS Simulator SDK typecheck passed: $(find Sources/JoJoIOSCore Sources/JoJoIOSApp ../JoJoKit/Sources/JoJoKit ../JoJoKit/Sources/JoJoCoreBindings -name '*.swift' | wc -l | tr -d ' ') files, zero errors."
