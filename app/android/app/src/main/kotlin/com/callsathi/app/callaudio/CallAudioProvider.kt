package com.callsathi.app.callaudio

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.net.Uri
import android.os.Binder
import android.os.Bundle
import android.os.Process

/**
 * Where [CallAudioMain] hands over its service. Only adb's shell can reach it:
 * the manifest asks for a permission apps cannot hold, and the uid is checked.
 */
class CallAudioProvider : ContentProvider() {
    private val alive = Binder()

    override fun onCreate(): Boolean = true

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle? {
        val uid = Binder.getCallingUid()
        if (uid != Process.SHELL_UID && uid != Process.ROOT_UID) throw SecurityException("Shell only")
        if (method != ATTACH) return null
        val service = extras?.getBinder(SERVICE) ?: return null
        CallAudioBridge.attachAdb(ICallAudio.Stub.asInterface(service))
        return Bundle().apply { putBinder(APP, alive) }
    }

    override fun query(uri: Uri, columns: Array<String>?, where: String?, args: Array<String>?, order: String?): Cursor? =
        null

    override fun getType(uri: Uri): String? = null

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun update(uri: Uri, values: ContentValues?, where: String?, args: Array<String>?): Int = 0

    override fun delete(uri: Uri, where: String?, args: Array<String>?): Int = 0

    companion object {
        const val ATTACH = "attach"
        const val SERVICE = "service"
        const val APP = "app"
    }
}
