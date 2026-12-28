import java.util.Base64

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// CALLSATHI_EMULATOR=1 keeps x86_64 for an emulator test build (see packaging below).
val emulatorBuild = System.getenv("CALLSATHI_EMULATOR") == "1"

// CALLSATHI_TEST_APP=1 makes "CallSathi Test", its own app with its own empty
// Memory. It installs next to the real CallSathi, which is signed with another
// key and holds the User's calls.
val testApp = System.getenv("CALLSATHI_TEST_APP") == "1"

// The download APK: `flutter build apk --dart-define=CALLSATHI_DOWNLOAD_BUILD=true`.
// One switch for both sides: Dart reads it with bool.fromEnvironment
// (lib/platform/build_variant.dart) and Gradle reads it here from the
// dart-defines Flutter passes (-Pdart-defines, each entry base64 of KEY=VALUE,
// --dart-define-from-file included). Without it this is the full APK, as before.
// The download APK merges src/download/AndroidManifest.xml, which removes the
// SMS permissions and the accessibility service that Google Play Protect
// blocks when an app is installed from a link. Same applicationId and
// signing key, so both are the same app.
val downloadBuild: Boolean = (findProperty("dart-defines") as String?)
    .orEmpty()
    .split(',')
    .filter { it.isNotBlank() }
    .map { String(Base64.getDecoder().decode(it), Charsets.UTF_8) }
    .any { it == "CALLSATHI_DOWNLOAD_BUILD=true" }

// VoiceGuard on the NPU (QNN HTP). The phone build swaps the plugin's
// onnxruntime-android 1.28.0 for the QNN build of the same runtime: the same
// ai.onnxruntime Java API and libonnxruntime.so, plus the QNN execution
// provider, so flutter_onnxruntime keeps running AASIST-L and int8 on the CPU.
// Both on the classpath would clash, so it is a substitution, not an addition.
// The QNN AAR is arm64 only: the emulator build keeps plain onnxruntime-android.
val ortQnn = "com.microsoft.onnxruntime:onnxruntime-android-qnn:1.29.0"
// ORT 1.29's POM asks for qnn-runtime 2.42.0, whose HTP skels stop at V81.
// 2.53.0 has libQnnHtpV85Skel.so for the iQOO 16 (SM8975) and matches the
// QAIRT 2.53 that compiled the NPU model's context binary. ORT's QNN EP
// accepts a newer minor QNN API (qnn_backend_manager.cc: "Major versions must
// match. The interface's minor version must be greater OR equal").
val qnnRuntime = "com.qualcomm.qti:qnn-runtime:2.53.0"
// libQnnHtpPrepare.so (91.6 MB) builds graphs on the phone. A precompiled
// context binary should not need it, but Qualcomm's QAIRT 2.53 tools guide
// still lists it for running a serialized context, so it ships until a phone
// run proves otherwise: CALLSATHI_QNN_PREPARE=0 drops it for that test.
val keepQnnPrepare = System.getenv("CALLSATHI_QNN_PREPARE") != "0"

// The public APK is signed with CallSathi's own key. The release workflow
// passes the keystore's path and password; every other build uses the debug
// key. Android refuses an update signed with another key, so losing this one
// means Users must uninstall, which erases their Memory.
val releaseKeystore: String? = System.getenv("CALLSATHI_KEYSTORE")?.takeIf { it.isNotEmpty() }

if (!emulatorBuild) {
    configurations.all {
        resolutionStrategy {
            dependencySubstitution {
                substitute(module("com.microsoft.onnxruntime:onnxruntime-android"))
                    .using(module(ortQnn))
                    .because("VoiceGuard on the NPU needs ONNX Runtime with the QNN execution provider")
            }
            force(qnnRuntime)
        }
    }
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

    // callaudio/ICallAudio.aidl: the app's line to the shell process.
    buildFeatures { aidl = true }

    defaultConfig {
        applicationId = if (testApp) "com.callsathi.app.test" else "com.callsathi.app"
        manifestPlaceholders["appLabel"] = if (testApp) "CallSathi Test" else "CallSathi"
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
    packaging {
        jniLibs {
            excludes += setOf("lib/armeabi-v7a/**", "lib/armeabi/**", "lib/x86/**")
            if (!emulatorBuild) {
                excludes += "lib/x86_64/**"
                // qnn-runtime ships every HTP generation, the old DSP and the
                // GPU backend. The iQOO 16 needs libQnnHtp.so, libQnnSystem.so
                // and the V85 stub and skel only.
                excludes += setOf("lib/*/libQnnDsp*.so", "lib/*/libQnnGpu.so")
                for (v in listOf("68", "69", "73", "75", "79", "81")) {
                    excludes += setOf("lib/*/libQnnHtpV${v}Skel.so", "lib/*/libQnnHtpV${v}Stub.so")
                }
                if (!keepQnnPrepare) excludes += "lib/*/libQnnHtpPrepare.so"
                // The DSP loads libQnnHtpV85Skel.so with fopen() from
                // nativeLibraryDir (ADSP_LIBRARY_PATH), which cannot read
                // inside the APK, so native libraries are extracted at install
                // (microsoft/onnxruntime#31353; Qualcomm's ai-hub-apps set
                // android:extractNativeLibs="true" for the same reason).
                useLegacyPackaging = true
            }
        }
    }

    signingConfigs {
        if (releaseKeystore != null) {
            create("release") {
                storeFile = file(releaseKeystore)
                storePassword = System.getenv("CALLSATHI_KEYSTORE_PASSWORD")
                keyAlias = "callsathi"
                keyPassword = System.getenv("CALLSATHI_KEYSTORE_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (releaseKeystore != null) "release" else "debug")
        }
    }

    // A build type's manifest outranks src/main's, so its tools:node="remove"
    // entries take out what main and the plugins declare.
    if (downloadBuild) {
        sourceSets.configureEach {
            if (name in setOf("debug", "profile", "release")) {
                manifest.srcFile("src/download/AndroidManifest.xml")
            }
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
    // Call audio with the speaker off (callaudio/CallAudioShizuku.kt). MIT.
    implementation("dev.rikka.shizuku:api:13.1.5")
    implementation("dev.rikka.shizuku:provider:13.1.5")
    // The Kotlin NPU host (voiceguard/VoiceGuardNpu.kt) uses the ORT Java API.
    if (emulatorBuild) {
        implementation("com.microsoft.onnxruntime:onnxruntime-android:1.28.0")
    } else {
        implementation(ortQnn)
        implementation(qnnRuntime)
    }
}

flutter {
    source = "../.."
}
