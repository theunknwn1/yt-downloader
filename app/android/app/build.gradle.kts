plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Flutter's Gradle plugin populates splits.abi with its default platforms when
// --split-per-abi is used, and AGP rejects ndk.abiFilters alongside splits.abi.
// So restrict ABIs per build type: splits.abi for split builds, ndk for universal.
// Release targets: 64-bit ARM (mobile) and x86_64 (PC/emulator). 32-bit ARM/x86 dropped.
val buildSplitPerAbi = project.hasProperty("split-per-abi")
val releaseAbis = listOf("arm64-v8a", "x86_64")

android {
    namespace = "com.mediastudio.mediastudio"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.mediastudio.mediastudio"
        minSdk = 24
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // Restrict to release ABIs so third-party AARs (e.g. youtubedl-android)
        // never add 32-bit ARM/x86 native libs to universal builds.
        if (!buildSplitPerAbi) {
            ndk {
                abiFilters.clear()
                abiFilters.addAll(releaseAbis)
            }
        }
    }

    if (buildSplitPerAbi) {
        splits {
            abi {
                isEnable = true
                reset()
                include("arm64-v8a", "x86_64")
                isUniversalApk = false
            }
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
            excludes.addAll(
                listOf(
                    "lib/x86/**",
                    // Android uses youtubedl-android's already-bundled FFmpeg binary (libffmpeg.so)
                    // instead of duplicating ~70 MB of ffmpeg-kit-full-gpl .so libraries.
                    "lib/**/libavcodec*.so",
                    "lib/**/libavdevice*.so",
                    "lib/**/libavfilter*.so",
                    "lib/**/libavformat*.so",
                    "lib/**/libavutil*.so",
                    "lib/**/libffmpegkit*.so",
                    "lib/**/libffprobe.so",
                    "lib/**/libswresample*.so",
                    "lib/**/libswscale*.so"
                )
            )
        }
    }

    signingConfigs {
        create("release") {
            val keystoreFile = file("mediastudio-release.jks")
            if (keystoreFile.exists()) {
                storeFile = keystoreFile
                storePassword = "mediastudio2026"
                keyAlias = "mediastudio"
                keyPassword = "mediastudio2026"
            }
        }
    }

    buildTypes {
        release {
            val keystoreFile = file("mediastudio-release.jks")
            signingConfig = if (keystoreFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    val youtubedlAndroid = "0.18.1"
    implementation("io.github.junkfood02.youtubedl-android:library:$youtubedlAndroid")
    implementation("io.github.junkfood02.youtubedl-android:ffmpeg:$youtubedlAndroid")
    implementation("io.github.junkfood02.youtubedl-android:aria2c:$youtubedlAndroid")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
}

flutter {
    source = "../.."
}
