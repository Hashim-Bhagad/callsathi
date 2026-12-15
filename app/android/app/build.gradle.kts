plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.callsathi.app"
    // permission_handler 13 and flutter_local_notifications 23 need 37.
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // flutter_local_notifications needs java.time on older runtimes.
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "com.callsathi.app"
        // 29: RoleManager (ROLE_CALL_SCREENING) and Call.Details.getCallDirection().
        minSdk = 29
        // Pinned at 36, not Flutter's default: on Android 17, apps that target
        // API 37 get plain OTP SMS only 3 hours late, which breaks the OTP shield.
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // arm64-v8a only, in debug and release. ndk.abiFilters had no effect with
    // Flutter's Gradle plugin (plugin AARs still brought other ABIs), so the
    // other ABIs' native libraries are dropped at packaging time instead.
    // jniLibs/arm64-v8a/libsqlite_vec.so and libsqlite3mc.so are kept.
    // CALLSATHI_EMULATOR=1 keeps x86_64 for an emulator test build
    // (--target-platform android-x64): the ARM translation in x86_64
    // emulators crashes while loading libonnxruntime.so. sqlite-vec has no
    // x86_64 build there, so Memory uses the blob scan.
    val emulatorBuild = System.getenv("CALLSATHI_EMULATOR") == "1"
    packaging {
        jniLibs {
            excludes += setOf("lib/armeabi-v7a/**", "lib/armeabi/**", "lib/x86/**")
            if (!emulatorBuild) excludes += "lib/x86_64/**"
        }
    }

    buildTypes {
        release {
            // Signed with the debug keys until the Final build has its own key.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
}

flutter {
    source = "../.."
}
