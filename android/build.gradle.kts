// Root build: plugin versions only. The Android Companion is a single-module
// Jetpack Compose app (see app/); AGP 8.9+ / Kotlin 2.0+ with the Compose
// compiler plugin, as required by the JoJo Listen native-shell task.
plugins {
    id("com.android.application") version "8.9.1" apply false
    id("org.jetbrains.kotlin.android") version "2.0.21" apply false
    id("org.jetbrains.kotlin.plugin.compose") version "2.0.21" apply false
}
