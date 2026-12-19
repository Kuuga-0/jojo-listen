plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "com.jojo.listen"
    compileSdk = 36 // matches ~/Library/Android/sdk/platforms/android-36

    defaultConfig {
        applicationId = "com.jojo.listen"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
    }

    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

// --- UniFFI artifacts (ADR-0004) -------------------------------------------
// The generated Kotlin bindings (src/main/java/dev/jojo/listen/core/jojo_uniffi.kt)
// and the native libs (src/main/jniLibs/{arm64-v8a,x86_64}/libjojo_uniffi.so) are
// build artifacts of the Rust core, produced by scripts/build-android-libs.sh and
// deliberately git-ignored (see android/README.md). This task regenerates them
// automatically whenever they are missing, so a clean clone builds with plain
// `./gradlew :app:assembleDebug` — it needs the Android NDK + Rust toolchains and
// honors -PjojoProfile=debug|release (default debug).

val uniffiBindingsFile = file("src/main/java/dev/jojo/listen/core/jojo_uniffi.kt")
val uniffiNativeLibs = listOf(
    "src/main/jniLibs/arm64-v8a/libjojo_uniffi.so",
    "src/main/jniLibs/x86_64/libjojo_uniffi.so",
)

/** Runs scripts/build-android-libs.sh to (re)generate the UniFFI artifacts. */
tasks.register("generateUniffiArtifacts") {
    group = "build"
    description =
        "Regenerates the UniFFI Kotlin bindings + native .so libs from the Rust core " +
            "(scripts/build-android-libs.sh) when they are missing."
    val profile = providers.gradleProperty("jojoProfile").orElse("debug")
    onlyIf { uniffiNativeLibs.any { !file(it).exists() } || !uniffiBindingsFile.exists() }
    doLast {
        val process = ProcessBuilder("bash", "scripts/build-android-libs.sh")
            .directory(rootDir.parentFile) // android/ is the Gradle root; the repo root is above
            .apply { environment()["JOJO_PROFILE"] = profile.get() }
            .inheritIO() // stream cargo/build output live
            .start()
        if (process.waitFor() != 0) {
            throw GradleException(
                "scripts/build-android-libs.sh failed — see output above " +
                    "(NDK + Rust toolchains required; see android/README.md)",
            )
        }
    }
}

tasks.named("preBuild") { dependsOn("generateUniffiArtifacts") }

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(composeBom)

    // Jetpack Compose (Material3 styled with Night-Glass tokens, see ui/theme).
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.activity:activity-compose:1.9.3")

    // ViewModels + collectAsStateWithLifecycle.
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")

    // Two-screen Companion navigation (Library -> Player).
    implementation("androidx.navigation:navigation-compose:2.8.5")

    // Media3: ExoPlayer playback, PlayerView surface, MediaSessionService for
    // lock-screen / Bluetooth headset controls (JoJoPlaybackService).
    implementation("androidx.media3:media3-exoplayer:1.5.1")
    implementation("androidx.media3:media3-ui:1.5.1")
    implementation("androidx.media3:media3-session:1.5.1")

    // EncryptedSharedPreferences (Android Keystore, AES256_GCM) — the ONLY
    // storage allowed for the LLM API key (never SQLite / plain prefs).
    implementation("androidx.security:security-crypto:1.1.0-alpha06")

    // UniFFI Kotlin bindings (T5) load the Rust core via JNA.
    implementation("net.java.dev.jna:jna:5.14.0@aar")

    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")

    debugImplementation("androidx.compose.ui:ui-tooling")

    // Pure JVM unit tests (PassTracker, AbLoopController, ViewModels).
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.9.0")
}
