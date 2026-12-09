# Android shell (T4 — not yet built)

Per ADR-0004, the Jetpack Compose + Media3 shell lives here. To materialize
the Rust core for it (NDK auto-detected from ANDROID_NDK_HOME or
~/Library/Android/sdk/ndk/*):

    ./scripts/build-android-libs.sh

which produces:

- `app/src/main/jniLibs/arm64-v8a/libjojo_uniffi.so` (device)
- `app/src/main/jniLibs/x86_64/libjojo_uniffi.so` (emulator)
- `app/src/main/java/dev/jojo/listen/core/jojo_uniffi.kt` — the UniFFI-generated
  Kotlin bindings (package `dev.jojo.listen.core`).

All are generated artifacts (gitignored); rerun the script after any `core/`
change. The API surface is summarized in ADR-0004.
