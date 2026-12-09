import AppKit
import JoJoMacCore

// JoJoMac — the pure-native macOS menubar shell for JoJo Listen
// (ADR-0004: AppKit + SwiftUI over the shared Rust core via UniFFI; zero
// WebView, zero Tauri).
//
// Bootstraps NSApplication as an accessory (menubar-only) app — no Dock
// icon, no Cmd+Tab entry (`LSUIElement` behaviour) — and hands control
// to `JoJoAppDelegate`, which builds the composition graph over the
// live Rust core (`LiveJoJoCoreClient.openDefault()`, SQLite in
// Application Support): the single reshaping `NightGlassPanel`, the tray
// `NSStatusItem`, the Carbon global shortcuts, the SwiftUI root view,
// and the LAN sync listener for the whole session.
//
// Top-level code in main.swift is MainActor-isolated under the Swift 6
// language mode, matching AppKit's threading contract.

let app = NSApplication.shared
let delegate = JoJoAppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
