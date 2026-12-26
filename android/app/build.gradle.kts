import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

// The release key lives outside this repository; without it only the debug build is made.
val sign = Properties().apply {
    val f = rootProject.file("../../../../signing/keystore.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

// versionCode grows by itself: the base below plus the number of commits, so new content always gets a new number.
// versionName is raised by hand when features or fixes change.
fun gitText(vararg args: String): String? = runCatching {
    providers.exec {
        workingDir(rootDir)
        commandLine("git", *args)
        isIgnoreExitValue = true
    }.standardOutput.asText.get().trim()
}.getOrNull()
val commitCount = gitText("rev-list", "--count", "HEAD")?.toIntOrNull() ?: 0

// A release APK is built from committed code only: uncommitted changes would share the last build's number.
if (gradle.startParameter.taskNames.any { it.contains("Release") }) {
    require(commitCount > 0) { "The Git history is needed to number a release build." }
    require(gitText("status", "--porcelain", "--untracked-files=no") == "") { "Commit the changes first, then build the release APK." }
}

android {
    namespace = "io.github.ibnkabed.locational"
    compileSdk = 36

    defaultConfig {
        applicationId = "io.github.ibnkabed.locational"
        minSdk = 31
        targetSdk = 36
        versionCode = 2 + commitCount     // the base is never lowered
        versionName = "1.1"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    // English only (owner, 2026-12-13): the libraries' own translations are left out, so nothing shows in another
    // language even on a phone set to one.
    androidResources {
        localeFilters += listOf("en")
    }

    signingConfigs {
        create("release") {
            if (sign.getProperty("storeFile") != null) {
                storeFile = rootProject.file("../../../../signing/ibnkabed-release.jks")
                storePassword = sign.getProperty("storePassword")
                keyAlias = sign.getProperty("keyAlias")
                keyPassword = sign.getProperty("keyPassword")
            }
        }
    }
    buildTypes {
        // The pass (Pass.kt) is required in what users get; the debug build used by the emulator UI test runs without it.
        debug {
            buildConfigField("boolean", "REQUIRE_PASS", "false")
        }
        release {
            isMinifyEnabled = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            buildConfigField("boolean", "REQUIRE_PASS", "true")
            signingConfig = signingConfigs.getByName("release")
        }
        // The release build as users get it (shrunk and obfuscated, pass required), signed with the debug key so the
        // emulator check in android.yml can install it: it must open and show the subscription screen.
        create("staging") {
            initWith(getByName("release"))
            signingConfig = signingConfigs.getByName("debug")
            matchingFallbacks += listOf("release")
        }
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2026.06.01")
    implementation(composeBom)
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.activity:activity-compose:1.12.4")
    implementation("androidx.core:core-ktx:1.17.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    // OpenStreetMap map with no key and no Google services.
    implementation("org.osmdroid:osmdroid-android:6.1.20")
    // Ed25519 check of the subscription pass (Android 12 has no Ed25519 of its own).
    implementation("org.bouncycastle:bcprov-jdk18on:1.79")
    testImplementation("junit:junit:4.13.2")

    // UI tests in the emulator (.github/workflows/android.yml)
    androidTestImplementation(composeBom)
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestImplementation("androidx.test:runner:1.7.0")
    androidTestImplementation("androidx.test:rules:1.7.0")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}
