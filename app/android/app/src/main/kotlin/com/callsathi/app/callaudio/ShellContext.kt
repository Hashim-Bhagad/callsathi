/*
 * Ported from scrcpy 5.1 (FakeContext.java, Workarounds.java).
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
 * Changes for CallSathi: rewritten in Kotlin, only what recording needs, and
 * it uses the ActivityThread Shizuku already made when there is one.
 */
package com.callsathi.app.callaudio

import android.annotation.SuppressLint
import android.annotation.TargetApi
import android.app.Application
import android.app.Instrumentation
import android.content.AttributionSource
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.ApplicationInfo
import android.os.Process
import android.util.Log

/** A Context that names com.android.shell, the package that may record calls. */
@TargetApi(31)
internal class ShellContext private constructor(base: Context) : ContextWrapper(base) {
    override fun getPackageName(): String = PACKAGE

    override fun getOpPackageName(): String = PACKAGE

    override fun getAttributionSource(): AttributionSource =
        AttributionSource.Builder(Process.SHELL_UID).setPackageName(PACKAGE).build()

    override fun getDeviceId(): Int = 0

    override fun getApplicationContext(): Context = this

    @SuppressLint("PrivateApi", "BlockedPrivateApi", "SoonBlockedPrivateApi", "DiscouragedPrivateApi")
    companion object {
        private const val PACKAGE = "com.android.shell"
        private val threadClass = Class.forName("android.app.ActivityThread")

        /** Call first on the process's main thread, after its Looper is ready. */
        fun create(): ShellContext {
            // Shizuku's starter has already called ActivityThread.systemMain().
            val existing = threadClass.getDeclaredMethod("currentActivityThread").invoke(null)
            val thread = existing ?: newActivityThread()
            val system = threadClass.getDeclaredMethod("getSystemContext").invoke(thread) as Context
            val context = ShellContext(system)
            if (existing == null) bestEffort("app context") { fillAppContext(thread, context) }
            return context
        }

        private fun newActivityThread(): Any {
            val thread = threadClass.getDeclaredConstructor().apply { isAccessible = true }.newInstance()
            set(thread, "sCurrentActivityThread", thread)
            set(thread, "mSystemThread", true)
            // In this order: a valid system context needs the configuration.
            bestEffort("configuration") { fillConfigurationController(thread) }
            bestEffort("app info") { fillAppInfo(thread) }
            return thread
        }

        private fun fillConfigurationController(thread: Any) {
            val controller = Class.forName("android.app.ConfigurationController")
                .getDeclaredConstructor(Class.forName("android.app.ActivityThreadInternal"))
                .apply { isAccessible = true }
                .newInstance(thread)
            set(thread, "mConfigurationController", controller)
        }

        private fun fillAppInfo(thread: Any) {
            val dataClass = Class.forName("android.app.ActivityThread\$AppBindData")
            val data = dataClass.getDeclaredConstructor().apply { isAccessible = true }.newInstance()
            dataClass.getDeclaredField("appInfo").apply { isAccessible = true }
                .set(data, ApplicationInfo().apply { packageName = PACKAGE })
            set(thread, "mBoundApplication", data)
        }

        private fun fillAppContext(thread: Any, context: Context) =
            set(thread, "mInitialApplication", Instrumentation.newApplication(Application::class.java, context))

        private fun set(thread: Any, field: String, value: Any) =
            threadClass.getDeclaredField(field).apply { isAccessible = true }.set(thread, value)

        private fun bestEffort(what: String, fill: () -> Unit) {
            try {
                fill()
            } catch (e: Throwable) {
                Log.d(CallAudioService.TAG, "Could not fill $what: $e")
            }
        }
    }
}
