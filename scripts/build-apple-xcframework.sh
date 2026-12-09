#!/usr/bin/env bash
#
# Build the Rust core for Apple platforms and package it for the macOS/iOS
# shells (ADR-0004).
#
#   ./scripts/build-apple-xcframework.sh               # macOS only (fast)
#   ./scripts/build-apple-xcframework.sh --all-targets  # macOS + iOS + iOS-sim
#
# Produces:
#   apple/JoJoKit/Frameworks/JoJoCoreFFI.xcframework   (static libs)
#   apple/JoJoKit/Sources/JoJoCoreBindings/JoJoCore.swift
#
# The Swift bindings are generated with UniFFI's library mode from the built
# static library — run through this repo's own bindgen binary
# (`cargo run -p jojo-uniffi --bin uniffi-bindgen`), so no global CLI install
# is needed.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

IOS_ENABLED=0
if [[ "${1:-}" == "--all-targets" ]]; then
  IOS_ENABLED=1
fi

PROFILE="${JOJO_PROFILE:-release}"
OUT_FRAMEWORK="$REPO_ROOT/apple/JoJoKit/Frameworks/JoJoCoreFFI.xcframework"
OUT_BINDINGS_DIR="$REPO_ROOT/apple/JoJoKit/Sources/JoJoCoreBindings"

# --- SDK plumbing ------------------------------------------------------------
# rustc/cc normally find Apple SDKs through `xcrun`. When that is unusable
# (e.g. an unaccepted Xcode license on a box), fall back to the SDK directory
# inside Xcode.app via SDKROOT, which rustc and the cc crate honor directly.
sdk_for() {
  local sdk_name="$1" platform="$2"
  unset SDKROOT
  if xcrun --sdk "$sdk_name" --show-sdk-path >/dev/null 2>&1; then
    return
  fi
  local fallback="/Applications/Xcode.app/Contents/Developer/Platforms/${platform}.platform/Developer/SDKs/${platform}.sdk"
  if [[ -d "$fallback" ]]; then
    echo "note: xcrun unusable for $sdk_name; using SDKROOT=$fallback"
    export SDKROOT="$fallback"
  else
    echo "error: no usable $sdk_name SDK (xcrun failed and $fallback is missing)" >&2
    exit 1
  fi
}

build_target() {
  local target="$1"
  echo "==> cargo build -p jojo-uniffi --target $target ($PROFILE)"
  cargo build -p jojo-uniffi --target "$target" --profile "$PROFILE"
}

LIB_TARGETS=(aarch64-apple-darwin)
sdk_for macosx MacOSX
build_target aarch64-apple-darwin

if [[ "$IOS_ENABLED" == "1" ]]; then
  sdk_for iphonesimulator iPhoneSimulator
  build_target aarch64-apple-ios-sim
  sdk_for iphoneos iPhoneOS
  build_target aarch64-apple-ios
  LIB_TARGETS+=(aarch64-apple-ios-sim aarch64-apple-ios)
fi

# --- Swift bindings (UniFFI library mode) ------------------------------------
# Host (macOS) build: make sure no iOS SDKROOT leaks in from the targets above.
sdk_for macosx MacOSX
echo "==> generating Swift bindings"
BINDGEN_OUT="$(mktemp -d)/swift"
trap 'rm -rf "$(dirname "$BINDGEN_OUT")"' EXIT
cargo run -p jojo-uniffi --bin uniffi-bindgen -- generate \
  --library "target/aarch64-apple-darwin/$PROFILE/libjojo_uniffi.a" \
  --language swift \
  --out-dir "$BINDGEN_OUT"

# --- Headers staging ----------------------------------------------------------
# Each slice needs a headers directory; the modulemap must be named
# `module.modulemap` so Swift Package Manager can import JoJoCoreFFI.
HEADERS_DIR="$(mktemp -d)/include"
mkdir -p "$HEADERS_DIR"
cp "$BINDGEN_OUT/JoJoCoreFFI.h" "$HEADERS_DIR/"
cp "$BINDGEN_OUT/JoJoCoreFFI.modulemap" "$HEADERS_DIR/module.modulemap"

# --- Package the xcframework --------------------------------------------------
echo "==> packaging JoJoCoreFFI.xcframework"
XCARGS=()
for target in "${LIB_TARGETS[@]}"; do
  XCARGS+=(-library "target/$target/$PROFILE/libjojo_uniffi.a" -headers "$HEADERS_DIR")
done
rm -rf "$OUT_FRAMEWORK"

# xcodebuild is the canonical packager. On a box where its license blocks
# command-line use, hand-assemble the same xcframework layout (Xcode accepts
# a manually-written one).
if xcodebuild -create-xcframework "${XCARGS[@]}" -output "$OUT_FRAMEWORK" >/dev/null 2>&1; then
  echo "  packaged with xcodebuild"
else
  echo "  note: xcodebuild -create-xcframework unavailable; assembling by hand"
  mkdir -p "$OUT_FRAMEWORK"
  for target in "${LIB_TARGETS[@]}"; do
    case "$target" in
      aarch64-apple-darwin) slice="macos-arm64";;
      aarch64-apple-ios) slice="ios-arm64";;
      aarch64-apple-ios-sim) slice="ios-arm64-simulator";;
      *) echo "error: unknown Apple target $target" >&2; exit 1;;
    esac
    mkdir -p "$OUT_FRAMEWORK/$slice/Headers"
    cp "target/$target/$PROFILE/libjojo_uniffi.a" "$OUT_FRAMEWORK/$slice/"
    cp "$HEADERS_DIR/"* "$OUT_FRAMEWORK/$slice/Headers/"
  done
  {
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    echo '<plist version="1.0">'
    echo '<dict>'
    echo '  <key>AvailableLibraries</key>'
    echo '  <array>'
    for target in "${LIB_TARGETS[@]}"; do
      case "$target" in
        aarch64-apple-darwin) id="macos-arm64"; platform="macos"; variant="";;
        aarch64-apple-ios) id="ios-arm64"; platform="ios"; variant="";;
        aarch64-apple-ios-sim) id="ios-arm64-simulator"; platform="ios"; variant="simulator";;
      esac
      echo '    <dict>'
      echo '      <key>HeadersPath</key>'
      echo '      <string>Headers</string>'
      echo '      <key>LibraryIdentifier</key>'
      echo "      <string>$id</string>"
      echo '      <key>LibraryPath</key>'
      echo '      <string>libjojo_uniffi.a</string>'
      echo '      <key>SupportedArchitectures</key>'
      echo '      <array>'
      echo '        <string>arm64</string>'
      echo '      </array>'
      echo '      <key>SupportedPlatform</key>'
      echo "      <string>$platform</string>"
      if [[ -n "$variant" ]]; then
        echo '      <key>SupportedPlatformVariant</key>'
        echo "      <string>$variant</string>"
      fi
      echo '    </dict>'
    done
    echo '  </array>'
    echo '  <key>CFBundlePackageType</key>'
    echo '  <string>XFWK</string>'
    echo '  <key>XCFrameworkFormatVersion</key>'
    echo '  <string>1.0</string>'
    echo '</dict>'
    echo '</plist>'
  } > "$OUT_FRAMEWORK/Info.plist"
fi

# --- Drop the Swift bindings into JoJoKit --------------------------------------
mkdir -p "$OUT_BINDINGS_DIR"
cp "$BINDGEN_OUT/JoJoCore.swift" "$OUT_BINDINGS_DIR/JoJoCore.swift"

echo
echo "Done:"
echo "  $OUT_FRAMEWORK"
echo "  $OUT_BINDINGS_DIR/JoJoCore.swift"
