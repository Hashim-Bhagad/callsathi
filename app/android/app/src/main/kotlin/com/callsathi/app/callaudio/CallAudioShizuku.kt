package com.callsathi.app.callaudio

import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import rikka.shizuku.Shizuku
import rikka.shizuku.ShizukuProvider

/** Starts [CallAudioService] through the Shizuku app. */
internal object CallAudioShizuku {
    private const val PACKAGE = ShizukuProvider.MANAGER_APPLICATION_ID
    private const val BIND_TIMEOUT_S = 5L
    private val main = Handler(Looper.getMainLooper())

    @Volatile private var service: ICallAudio? = null
    private var waiting: CompletableFuture<ICallAudio>? = null

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            service = ICallAudio.Stub.asInterface(binder)
            service?.let { waiting?.complete(it) }
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            service = null
            waiting?.completeExceptionally(IllegalStateException("The helper ended"))
        }
    }

    /** The names are CallAudioState's in Dart. */
    fun state(context: Context): String = try {
        when {
            Shizuku.pingBinder() && !Shizuku.isPreV11() ->
                if (Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED) "ready" else "needsPermission"
            isInstalled(context) -> "notRunning"
            else -> "notInstalled"
        }
    } catch (_: RuntimeException) {
        "notRunning" // Shizuku stopped between the two calls.
    }

    /** The next step for the User: install Shizuku, open it, or allow CallSathi. */
    fun requestAccess(context: Context) {
        when (state(context)) {
            "notInstalled" -> try {
                open(context, Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=$PACKAGE")))
            } catch (_: ActivityNotFoundException) {
                open(context, Intent(Intent.ACTION_VIEW, Uri.parse("https://play.google.com/store/apps/details?id=$PACKAGE")))
            }
            "notRunning" -> openShizuku(context)
            // After "Deny and don't ask again" Shizuku shows no dialog, so open its app list instead.
            "needsPermission" ->
                if (Shizuku.shouldShowRequestPermissionRationale()) openShizuku(context) else Shizuku.requestPermission(1)
        }
    }

    /** Waits for the service, so never call it on the main thread. Later calls reuse it. */
    fun connect(context: Context): ICallAudio {
        check(Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED) { "Not allowed in Shizuku" }
        alive()?.let { return it }
        val result = CompletableFuture<ICallAudio>()
        main.post {
            // An earlier bind may have answered after its wait was over.
            service?.takeIf { it.asBinder().isBinderAlive }?.let {
                result.complete(it)
                return@post
            }
            waiting = result
            try {
                Shizuku.bindUserService(args(context), connection)
            } catch (e: RuntimeException) {
                result.completeExceptionally(e)
            }
        }
        return result.get(BIND_TIMEOUT_S, TimeUnit.SECONDS)
    }

    /** The next [connect] starts a new process instead of getting [old] back. */
    fun retire(context: Context, old: ICallAudio) {
        if (service !== old) return
        service = null
        runCatching { within(ANSWER_MS) { Shizuku.unbindUserService(args(context), connection, true) } }
    }

    private fun args(context: Context) =
        Shizuku.UserServiceArgs(ComponentName(context.packageName, CallAudioService::class.java.name))
            .daemon(false)
            .tag("callaudio")
            .version(CallAudioService.VERSION)
            .processNameSuffix("callaudio")

    private fun alive(): ICallAudio? = service?.takeIf(::answers)

    private fun isInstalled(context: Context): Boolean = try {
        context.packageManager.getPackageInfo(PACKAGE, 0)
        true
    } catch (_: PackageManager.NameNotFoundException) {
        false
    }

    private fun openShizuku(context: Context) {
        context.packageManager.getLaunchIntentForPackage(PACKAGE)?.let { open(context, it) }
    }

    private fun open(context: Context, intent: Intent) =
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}
