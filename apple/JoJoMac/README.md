# JoJoMac

The **pure-native macOS shell** for JoJo Listen — a menubar utility built
on AppKit + SwiftUI, importing the shared [`JoJoKit`](../JoJoKit) package,
with **zero WebView and zero Tauri** (`docs/adr/0004`). It completely
replaces the legacy Tauri desktop shell.

## Layout

| Path | Contents |
|---|---|
| `Sources/JoJoMacCore/` | All testable shell logic — the pure surface state machine (`SurfaceState`), window anchor math (`WindowAnchorCalculator`), the single reshaping `NightGlassPanel` + `WindowSurfaceController`, the Panic / Audio-only coordinator (`StealthController`), the global-shortcut registry (`GlobalShortcutManager` + Carbon `CarbonHotkeyBackend`), the DI container (`MacAppContainer`), native file import (`ClipImporter`), the tray (`StatusBarController`), the observable composition root (`MacShellModel`), the `NSApplication` bootstrap (`JoJoAppDelegate`), and the three SwiftUI surfaces |
| `Sources/JoJoMac/` | The executable entry point (`main.swift`) — accessory `NSApplication` + `JoJoAppDelegate` |
| `Tests/JoJoMacTests/` | Swift Testing suite: surface transitions, content-protection invariant, Panic/ghost snapshots, anchor clamping, shortcut registry via the fake backend |
| `Resources/Info.plist` | The `.app` bundle's Info.plist for packaging (`LSUIElement`, `NSLocalNetworkUsageDescription`, `NSBonjourServices`) |

## Architecture invariants

- **One window, three Surfaces.** A single `NightGlassPanel` (borderless,
  `.nonactivatingPanel`, transparent, floating) reshapes at runtime
  between **Popover** (~360×520, anchored under the tray icon), **Mini**
  (~400×280, compact player), and **Subtitle-bar** (~680×110, sub-only
  overlay with true click-through). Never a second window, never a
  WebView.
- **Content protection always on.** `panel.sharingType = .none` across
  every Surface — screen captures, recordings, and screen shares never
  leak the subtitles. Re-asserted on every window mutation.
- **Menubar accessory.** `LSUIElement` + `NSApplication` accessory policy:
  no Dock icon, no Cmd+Tab. The tray icon (SF Symbols `headphones`,
  `waveform` while playing) is the persistent control surface:
  left-click toggles the popover (or restores from Panic / ghost),
  right-click opens the hands-free menu.
- **Panic (boss-key) & Audio-only (ghost)** (`CONTEXT.md`): Panic hides +
  pauses + mutes and restores the exact prior Surface/frame/mute state;
  ghost mode keeps the audio playing with zero visible window.
- **The core seam.** Everything flows through `MacAppContainer`:
  `any JoJoCoreClient` + `any SecretStore`. The default container runs the
  **live Rust core** — `LiveJoJoCoreClient.openDefault()`, SQLite at
  `~/Library/Application Support/JoJoListen/jojo-listen.db` with media
  under `…/JoJoListen/media` — and the delegate starts the LAN sync
  listener at launch, stopping it on terminate. Previews and unit tests
  use `makeInMemory()`.

  API keys live **only** in the OS Keychain (`KeychainStore`) and are
  passed into LLM calls per request — never in SQLite, never in a file.
- **Per-shell native state.** Window positions persist per Surface in
  `UserDefaults` (`com.jojo.listen.mac.surfaceFrames`); domain state
  lives in the core's SQLite, never in the shell.

## Global shortcuts (macOS prefix ⌃⌘)

Mirrors the legacy (removed) Tauri shortcut registry plus two Step-4 study
actions, registered via Carbon `RegisterEventHotKey`:

| Action | Key | Action | Key |
|---|---|---|---|
| Play / Pause | `⌃⌘P` | Cycle subtitle mode | `⌃⌘S` |
| Seek backward | `⌃⌘[` | Toggle click-through | `⌃⌘T` |
| Seek forward | `⌃⌘]` | Toggle drill mode | `⌃⌘D` |
| Previous line | `⌃⌘;` | Mark needs-work | `⌃⌘M` |
| Next line | `⌃⌘'` | **Panic (boss key)** | `⌃⌘H` |
| Set A / B point | `⌃⌘A` / `⌃⌘B` | Toggle audio-only | `⌃⌘O` |
| Toggle A–B loop | `⌃⌘L` | Open settings | `⌃⌘,` |
| Clear A–B loop | `⌃⌘K` | Close analysis / hide | `⌃⌘Esc` |
| Slower / Faster | `⌃⌘-` / `⌃⌘=` | Show / hide popover | `⌃⌘J` |

## Building & testing on this machine

`xcode-select` points at CommandLineTools and Xcode 27.1's license is
unaccepted, so the SwiftUI / Observation macro plugins must be passed
explicitly (see `../JoJoKit/README.md`):

```sh
cd apple/JoJoMac
PLUGINS="-Xswiftc -plugin-path -Xswiftc /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
swift build $PLUGINS
swift test $PLUGINS
```

Running the shell directly:

```sh
swift run JoJoMac $PLUGINS
```

Packaging a real `.app` bundle (so `Resources/Info.plist` applies
`LSUIElement` and the Bonjour entitlements) is the installer script's
job, built in a follow-up task; `swift run` already enforces the
accessory policy at runtime via `NSApplication.setActivationPolicy`.
