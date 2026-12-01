plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
    id("io.sentry.android.gradle")
}

android {
    namespace = "com.contactlogo"
    // Google Play has required targetSdk 35 for new and updated app submissions
    // since August 2025 (CL-24); targetSdk stays at 35. compileSdk is bumped to
    // 37 because Compose BOM 2026.08.00's artifacts require compiling against
    // API 37 or later (androidx.compose.* 1.12.0) -- this is a compile-time-only
    // change and does not affect targetSdk/minSdk runtime behavior.
    compileSdk {
        version = release(37) {
            minorApiLevel = 1
        }
    }

    defaultConfig {
        applicationId = "com.contactlogo"
        minSdk = 26
        targetSdk = 35
        versionCode = 2
        versionName = "1.0.1"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        vectorDrawables {
            useSupportLibrary = true
        }

        // Compile-time DSN only.  Empty when SENTRY_DSN is unset so the SDK stays dark in CI.
        val sentryDsn = (System.getenv("SENTRY_DSN") ?: "")
            .replace("\\", "\\\\")
            .replace("\"", "\\\"")
        buildConfigField("String", "SENTRY_DSN", "\"$sentryDsn\"")
    }

    buildTypes {
        release {
            // R8 was shipping disabled for release builds (CL-24); enabled with
            // the project's own proguard-rules.pro (previously referenced but
            // absent, so this block silently did nothing).
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    // jvmTarget defaults to compileOptions.targetCompatibility under built-in
    // Kotlin (AGP 9+), so no separate kotlinOptions/kotlin.compilerOptions
    // block is needed here.
    buildFeatures {
        compose = true
        buildConfig = true
    }
    // Compose compiler version now tracks the org.jetbrains.kotlin.plugin.compose
    // plugin version above; kotlinCompilerExtensionVersion is obsolete post-Kotlin 2.0.
    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
}

// A CI log that says only "see the HTML report" cannot be diagnosed from a CI
// log.  Print the failing test, its assertion, and the stack.
tasks.withType<Test>().configureEach {
    testLogging {
        events("failed", "skipped")
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
        showExceptions = true
        showCauses = true
        showStackTraces = true
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.19.1")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.11.1")
    implementation("androidx.activity:activity-compose:1.13.0")
    // lintVitalRelease: Activity Result APIs require Fragment 1.3+.
    implementation("androidx.fragment:fragment-ktx:1.9.1")
    implementation(platform("androidx.compose:compose-bom:2026.11.01"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.11.1")
    implementation("io.coil-kt:coil-compose:2.7.0")
    implementation("io.coil-kt:coil-svg:2.7.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")
    implementation("com.google.android.play:app-update:2.1.0")
    // Crash + ANR + Replay + profiling.  Mapping upload is the Gradle plugin below.
    implementation("io.sentry:sentry-android:8.65.1")

    debugImplementation("androidx.compose.ui:ui-tooling")
    debugImplementation("androidx.compose.ui:ui-test-manifest")

    testImplementation("junit:junit:4.13.2")
}

val sentryAuthToken = (System.getenv("SENTRY_AUTH_TOKEN") ?: "").trim()
val uploadSentrySymbols = sentryAuthToken.isNotEmpty()
val sentryOrg = (System.getenv("SENTRY_ORG") ?: "simple-with-us").trim()
// GitHub Actions must not fail the APK when the token is missing or
// scoped to another org (ship-testflight contract).  Local / Play
// ships still auto-upload when SENTRY_AUTH_TOKEN is set.
val sentryAutoUpload = uploadSentrySymbols && System.getenv("GITHUB_ACTIONS") != "true"

sentry {
    org.set(sentryOrg)
    projectName.set(System.getenv("SENTRY_PROJECT")?.trim().orEmpty().ifEmpty { "contactlogo" })
    authToken.set(sentryAuthToken)
    includeProguardMapping.set(true)
    autoUploadProguardMapping.set(sentryAutoUpload)
    includeSourceContext.set(sentryAutoUpload)
    autoUploadSourceContext.set(sentryAutoUpload)
    ignoredBuildTypes.set(setOf("debug"))
    autoInstallation {
        enabled.set(false)
    }
    tracingInstrumentation {
        enabled.set(false)
    }
}
