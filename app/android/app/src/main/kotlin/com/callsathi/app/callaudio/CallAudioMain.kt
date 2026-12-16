/*
 * The provider lookup is ported from scrcpy 5.1 (wrappers/ActivityManager.java,
 * wrappers/ContentProvider.java).
 *
 * Copyright (C) 2018 Genymobile
 * Copyright (C) 2018-2026 Romain Vimont
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 *
 * Changes for CallSathi: rewritten in Kotlin, for Android 12 and later, and
 * for CallSathi's own provider.
 */
package com.callsathi.app.callaudio

import android.annotation.SuppressLint
import android.annotation.TargetApi
import android.content.AttributionSource
import android.os.Binder
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.os.Looper
import android.util.Log
import kotlin.system.exitProcess

/**
 * Starts [CallAudioService] from a computer, for phones where Shizuku does not
 * work: `tools/call_audio/start.sh`. Hands the service to the app and ends
 * when the app's process does.
 */
@TargetApi(31)
object CallAudioMain {
    private const val TAG = CallAudioService.TAG
    private const val APP = "com.callsathi.app"

    // A death link lasts only while its binder is held.
    private var app: IBinder? = null

    @JvmStatic
    fun main(args: Array<String>) {
        try {
            check(Build.VERSION.SDK_INT >= 31) { "Call audio needs Android 12 or later" }
            @Suppress("DEPRECATION")
            if (Looper.getMainLooper() == null) Looper.prepareMainLooper()
            val shell = ShellContext.create()
            val uid = shell.packageManager.getApplicationInfo(APP, 0).uid
            app = attach(CallAudioService(uid), shell.attributionSource, uid / 100_000).also {
                it.linkToDeath({ exitProcess(0) }, 0)
            }
            Log.i(TAG, "CallSathi took the helper")
        } catch (e: Throwable) {
            Log.e(TAG, "Could not start the helper", e)
            exitProcess(1)
        }
        Looper.loop()
    }

    /** Calls [CallAudioProvider] without an app Context. Returns a binder that lives as long as the app. */
    @SuppressLint("PrivateApi", "DiscouragedPrivateApi")
    private fun attach(service: CallAudioService, source: AttributionSource, userId: Int): IBinder {
        val authority = "$APP.callaudio"
        val token = Binder()
        val text = String::class.java
        val manager = checkNotNull(
            Class.forName("android.app.ActivityManagerNative").getDeclaredMethod("getDefault").invoke(null),
        )
        val holder = manager.javaClass
            .getMethod("getContentProviderExternal", text, Int::class.javaPrimitiveType, IBinder::class.java, text)
            .invoke(manager, authority, userId, token, null)
        checkNotNull(holder) { "CallSathi's provider was not found" }
        try {
            val provider = holder.javaClass.getDeclaredField("provider").apply { isAccessible = true }.get(holder)
            val extras = Bundle().apply { putBinder(CallAudioProvider.SERVICE, service) }
            val reply = Class.forName("android.content.IContentProvider")
                .getMethod("call", AttributionSource::class.java, text, text, text, Bundle::class.java)
                .invoke(provider, source, authority, CallAudioProvider.ATTACH, null, extras) as Bundle?
            return checkNotNull(reply?.getBinder(CallAudioProvider.APP)) { "CallSathi did not answer" }
        } finally {
            manager.javaClass.getMethod("removeContentProviderExternal", text, IBinder::class.java)
                .invoke(manager, authority, token)
        }
    }
}
