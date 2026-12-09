# Apple shells (T2/T3 — not yet built)

Per ADR-0004, the macOS (JoJoMac) and iOS (JoJoIOS) shells plus the shared
Swift package (JoJoKit) live here. To materialize the Rust core for them:

    ./scripts/build-apple-xcframework.sh --all-targets

which produces:

- `JoJoKit/Frameworks/JoJoCoreFFI.xcframework` — static libs for
  `aarch64-apple-darwin`, `aarch64-apple-ios`, `aarch64-apple-ios-sim`.
- `JoJoKit/Sources/JoJoCoreBindings/JoJoCore.swift` — the UniFFI-generated
  Swift module `JoJoCore` (records, enums, errors, the `JoJoCore` object,
  and the `PassTrackerHandle` / `AbLoopHandle` / `DrillModeHandle` objects).

Both are generated artifacts (gitignored); rerun the script after any
`core/` change. The API surface is summarized in ADR-0004.
