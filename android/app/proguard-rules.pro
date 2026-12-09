# Keep UniFFI-generated bindings + JNA intact when minification is ever enabled.
-keep class uniffi.** { *; }
-keep class com.sun.jna.** { *; }
-dontwarn com.sun.jna.**
