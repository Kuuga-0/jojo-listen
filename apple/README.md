# Apple shells (JoJoKit + JoJoMac + JoJoIOS)

Per ADR-0004, the macOS shell (JoJoMac), the iOS Companion shell
(JoJoIOS), and their shared Swift package (JoJoKit) live here — all
running on the **real Rust core** through UniFFI.

`apple/project.yml` is the single XcodeGen spec for both app targets:

```sh
xcodegen generate --spec apple/project.yml   # writes the gitignored apple/JoJo.xcodeproj
```

The Info.plists are generated from the spec (deterministic) and tracked;
edit them in `project.yml`, never by hand.

To materialize the Rust core for the Swift packages:

    ./scripts/build-apple-xcframework.sh --all-targets

which produces:

- `JoJoKit/Frameworks/JoJoCoreFFI.xcframework` — static libs for
  `aarch64-apple-darwin`, `aarch64-apple-ios`, `aarch64-apple-ios-sim`.
- `JoJoKit/Sources/JoJoCoreBindings/JoJoCore.swift` — the UniFFI-generated
  Swift bindings (records, enums, errors, the `JoJoCore` object, and the
  `PassTrackerHandle` / `AbLoopHandle` / `DrillModeHandle` objects).

Both are generated artifacts (gitignored); rerun the script after any
`core/` change. JoJoKit wraps them behind `LiveJoJoCoreClient` — the
production `JoJoCoreClient` — so no view, view model, or shell ever
touches FFI directly. The API surface is summarized in ADR-0004.
