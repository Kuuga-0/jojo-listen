#!/usr/bin/env bash
#
# Build the Rust core for Android and lay out the JNI libraries + Kotlin
# bindings (ADR-0004).
#
#   ./scripts/build-android-libs.sh
#
# Produces:
#   android/app/src/main/jniLibs/arm64-v8a/libjojo_uniffi.so   (device)
#   android/app/src/main/jniLibs/x86_64/libjojo_uniffi.so      (emulator)
#   android/app/src/main/java/dev/jojo/listen/core/jojo_uniffi.kt
#
# The NDK is auto-detected from $ANDROID_NDK_HOME or the newest
# $HOME/Library/Android/sdk/ndk/*; bindings are generated with this repo's own
# bindgen binary (`cargo run -p jojo-uniffi --bin uniffi-bindgen`).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

PROFILE="${JOJO_PROFILE:-release}"
JNI_DIR="$REPO_ROOT/android/app/src/main/jniLibs"
KOTLIN_OUT="$REPO_ROOT/android/app/src/main/java"

# --- NDK detection -------------------------------------------------------------
if [[ -n "${ANDROID_NDK_HOME:-}" && -d "${ANDROID_NDK_HOME:-}" ]]; then
  NDK="$ANDROID_NDK_HOME"
else
  NDK="$(ls -d "$HOME/Library/Android/sdk/ndk/"* 2>/dev/null | sort -V | tail -1 || true)"
fi
if [[ -z "$NDK" || ! -d "$NDK" ]]; then
  echo "error: Android NDK not found — set ANDROID_NDK_HOME or install one under ~/Library/Android/sdk/ndk" >&2
  exit 1
fi
echo "==> using NDK: $NDK"

# The NDK ships one clang-wrapper per target + API level; pick the newest
# installed API level >= 24 that has both wrappers.
TOOLCHAIN="$(ls -d "$NDK/toolchains/llvm/prebuilt/"*/ | head -1)"
API=$(ls "$TOOLCHAIN/bin" \
  | sed -nE 's/^aarch64-linux-android([0-9]+)-clang$/\1/p' \
  | sort -rn | head -1 || true)
API=${API:-24}
(( API < 24 )) && API=24
echo "==> toolchain: $TOOLCHAIN (API $API)"

# --- Cross-compile ---------------------------------------------------------------
build_android() {
  local triple="$1" jni_abi="$2"
  echo "==> cargo build -p jojo-uniffi --target $triple ($PROFILE)"
  local triple_u="${triple//-/_}"
  # cargo's linker env var is uppercased; cc-rs's CC/AR vars keep the triple's
  # own case with underscores (CC_aarch64_linux_android).
  local linker_var="CARGO_TARGET_$(echo "$triple_u" | tr 'a-z_' 'A-Z_')_LINKER"
  local cc_var="CC_${triple_u}"
  local ar_var="AR_${triple_u}"
  env \
    "$linker_var=$TOOLCHAIN/bin/${triple}${API}-clang" \
    "$cc_var=$TOOLCHAIN/bin/${triple}${API}-clang" \
    "$ar_var=$TOOLCHAIN/bin/llvm-ar" \
    cargo build -p jojo-uniffi --target "$triple" --profile "$PROFILE"

  mkdir -p "$JNI_DIR/$jni_abi"
  cp "target/$triple/$PROFILE/libjojo_uniffi.so" "$JNI_DIR/$jni_abi/libjojo_uniffi.so"
  echo "  -> $JNI_DIR/$jni_abi/libjojo_uniffi.so"
}

build_android aarch64-linux-android arm64-v8a
build_android x86_64-linux-android x86_64

# --- Kotlin bindings ---------------------------------------------------------------
# Library mode reads the metadata out of a cdylib; the macOS host build is the
# cheapest place to get one.
echo "==> generating Kotlin bindings"
cargo build -p jojo-uniffi --profile "$PROFILE"
BINDGEN_OUT="$(mktemp -d)/kotlin"
trap 'rm -rf "$(dirname "$BINDGEN_OUT")"' EXIT
cargo run -p jojo-uniffi --bin uniffi-bindgen -- generate \
  --library "target/$PROFILE/libjojo_uniffi.dylib" \
  --language kotlin \
  --out-dir "$BINDGEN_OUT"

# Preserve the package directory (dev/jojo/listen/core) under the java root.
find "$BINDGEN_OUT" -name '*.kt' | while read -r kt; do
  rel="${kt#"$BINDGEN_OUT"/}"
  mkdir -p "$KOTLIN_OUT/$(dirname "$rel")"
  cp "$kt" "$KOTLIN_OUT/$rel"
  echo "  -> $KOTLIN_OUT/$rel"
done
echo
echo "Done. Copy the package into your Gradle source set if android/app is not yet a module."
