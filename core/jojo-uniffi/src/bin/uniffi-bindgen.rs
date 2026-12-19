//! The UniFFI bindings generator binary.
//!
//! Lets build scripts generate Swift and Kotlin bindings straight from this
//! workspace — `cargo run -p jojo-uniffi --bin uniffi-bindgen -- generate
//! --library <built-lib> --language swift --out-dir <dir>` — without a
//! globally installed uniffi-bindgen CLI.

fn main() {
    uniffi::uniffi_bindgen_main();
}
