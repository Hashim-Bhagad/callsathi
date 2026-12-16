# R8 rules for release builds. Flutter's Gradle plugin adds this file to the
# release build type automatically (profile builds are not minified).

# ONNX Runtime (VoiceGuard): its native code finds Java classes and methods by
# name over JNI, and the AAR ships no consumer rules. Without this, a release
# APK crashes when the model session is created. Source: ONNX Runtime "Build
# for Android" docs and microsoft/onnxruntime#14379.
-keep class ai.onnxruntime.** { *; }

# Call audio: Shizuku and app_process load these by name in a shell process.
-keep class com.callsathi.app.callaudio.CallAudioService { public <init>(android.content.Context); }
-keep class com.callsathi.app.callaudio.CallAudioMain { public static void main(java.lang.String[]); }
-keep class com.callsathi.app.callaudio.ICallAudio* { *; }
