#!/bin/bash
# Typechecks every JoJoKit + JoJoIOS Swift source file against the real
# iPhoneSimulator SDK (iOS 17 arm64) — verifying ALL `#if os(iOS)` code
# (UIKit haptics, AVAudioSession, MediaPlayer Now Playing / remote
# commands, SwiftUI views, the @main app entry) compiles cleanly with
# zero diagnostics, without needing an Xcode project.
#
# Two `swiftc` invocations can't resolve cross-module `import`s inline, so
# the flow is three phases:
#   1. emit JoJoKit as an iOS-simulator .swiftmodule,
#   2. emit JoJoIOSCore against it (a full semantic check of every core
#      source file),
#   3. typecheck JoJoIOSApp (the `@main` entry) against both.
set -euo pipefail
cd "$(dirname "$0")/.."   # apple/JoJoIOS

XCODE=/Applications/Xcode.app
SIM_SDK="$XCODE/Contents/Developer/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk"
TARGET=arm64-apple-ios17.0-simulator
TOOLCHAIN_PLUGINS="$XCODE/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/plugins"
MODULES_DIR=.build/ios-modules

mkdir -p "$MODULES_DIR"

echo "==> Phase 1: emitting JoJoKit for $TARGET"
swiftc -emit-module \
  -sdk "$SIM_SDK" \
  -target "$TARGET" \
  -parse-as-library \
  -module-name JoJoKit \
  -plugin-path "$TOOLCHAIN_PLUGINS" \
  -o "$MODULES_DIR/JoJoKit.swiftmodule" \
  $(find ../JoJoKit/Sources/JoJoKit -name "*.swift")

echo "==> Phase 2: emitting JoJoIOSCore against it (full semantic check)"
swiftc -emit-module \
  -sdk "$SIM_SDK" \
  -target "$TARGET" \
  -parse-as-library \
  -module-name JoJoIOSCore \
  -I "$MODULES_DIR" \
  -plugin-path "$TOOLCHAIN_PLUGINS" \
  -o "$MODULES_DIR/JoJoIOSCore.swiftmodule" \
  $(find Sources/JoJoIOSCore -name "*.swift")

echo "==> Phase 3: typechecking JoJoIOSApp for $TARGET"
swiftc -typecheck \
  -sdk "$SIM_SDK" \
  -target "$TARGET" \
  -parse-as-library \
  -I "$MODULES_DIR" \
  -plugin-path "$TOOLCHAIN_PLUGINS" \
  $(find Sources/JoJoIOSApp -name "*.swift")

echo "==> iOS Simulator SDK typecheck passed: $(find Sources/JoJoIOSCore Sources/JoJoIOSApp ../JoJoKit/Sources/JoJoKit -name '*.swift' | wc -l | tr -d ' ') files, zero errors."
