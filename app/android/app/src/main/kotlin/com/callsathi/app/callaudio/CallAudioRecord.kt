/*
 * Ported from scrcpy 5.1 (AudioDirectCapture.java, Workarounds.java).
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
 * Changes for CallSathi: rewritten in Kotlin, VOICE_CALL only, Android 12 and
 * later only, 16 kHz first, and the fallback also covers other failures of
 * AudioRecord.Builder than the NullPointerException.
 */
package com.callsathi.app.callaudio

import android.annotation.SuppressLint
import android.annotation.TargetApi
import android.content.AttributionSource
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.Looper
import android.os.Parcel
import android.util.Log
import java.lang.ref.WeakReference

/** Opens AudioSource.VOICE_CALL: both voices of the call, speaker on or off. */
@TargetApi(31)
@SuppressLint("MissingPermission", "WrongConstant", "PrivateApi", "BlockedPrivateApi", "SoonBlockedPrivateApi", "DiscouragedPrivateApi")
internal object CallAudioRecord {
    private const val TAG = CallAudioService.TAG
    private const val SOURCE = MediaRecorder.AudioSource.VOICE_CALL
    private const val CHANNELS = AudioFormat.CHANNEL_IN_STEREO
    private const val ENCODING = AudioFormat.ENCODING_PCM_16BIT

    /** A running recorder at 16 kHz, or at 48 kHz on a phone that refuses that. */
    fun open(context: ShellContext): AudioRecord {
        for (rate in intArrayOf(16_000, 48_000)) {
            var record: AudioRecord? = null
            try {
                record = create(context, rate)
                record.startRecording()
                val got = "${record.sampleRate} Hz, ${record.channelCount} channels"
                if (record.recordingState == AudioRecord.RECORDSTATE_RECORDING &&
                    record.sampleRate == rate && record.channelCount == 2
                ) {
                    Log.i(TAG, "Recording the call at $got")
                    return record
                }
                Log.w(TAG, "The recorder did not start at $rate Hz (it says $got)")
            } catch (e: Exception) {
                logFailure("Could not record at $rate Hz", e)
            }
            record?.release()
        }
        throw IllegalStateException("This phone did not open call audio")
    }

    private fun create(context: ShellContext, rate: Int): AudioRecord {
        val bufferSize = 8 * AudioRecord.getMinBufferSize(rate, CHANNELS, ENCODING)
        check(bufferSize > 0) { "Format not supported" }
        return try {
            AudioRecord.Builder()
                .setContext(context)
                .setAudioSource(SOURCE)
                .setAudioFormat(
                    AudioFormat.Builder().setEncoding(ENCODING).setSampleRate(rate).setChannelMask(CHANNELS).build(),
                )
                .setBufferSizeInBytes(bufferSize)
                .build()
        } catch (e: RuntimeException) {
            // AudioRecord.Builder throws a NullPointerException on vivo phones:
            // https://github.com/Genymobile/scrcpy/issues/3805
            logFailure("AudioRecord.Builder failed, using the vivo workaround", e)
            createWithoutConstructor(context, rate, bufferSize)
        }
    }

    /**
     * vivo changed AudioRecord's constructor so it needs a Context from a real
     * app. This makes an empty AudioRecord and fills it in the way the normal
     * constructor does, so the changed code never runs.
     */
    private fun createWithoutConstructor(context: ShellContext, rate: Int, bufferSize: Int): AudioRecord {
        val type = AudioRecord::class.java
        val int = Int::class.javaPrimitiveType
        val long = Long::class.javaPrimitiveType
        val record = type.getDeclaredConstructor(long).apply { isAccessible = true }.newInstance(0L)
        fun set(field: String, value: Any) =
            type.getDeclaredField(field).apply { isAccessible = true }.set(record, value)

        set("mRecordingState", AudioRecord.RECORDSTATE_STOPPED)
        set("mInitializationLooper", Looper.myLooper() ?: Looper.getMainLooper())

        val attributes = AudioAttributes.Builder()
            .also { AudioAttributes.Builder::class.java.getMethod("setInternalCapturePreset", int).invoke(it, SOURCE) }
            .build()
        set("mAudioAttributes", attributes)
        type.getDeclaredMethod("audioParamCheck", int, int, int).apply { isAccessible = true }
            .invoke(record, SOURCE, rate, ENCODING)
        set("mChannelCount", 2)
        set("mChannelMask", CHANNELS)
        type.getDeclaredMethod("audioBuffSizeCheck", int).apply { isAccessible = true }.invoke(record, bufferSize)

        val rates = intArrayOf(rate)
        val session = intArrayOf(AudioManager.AUDIO_SESSION_ID_GENERATE)
        val self = WeakReference(record)
        val scoped = AttributionSource::class.java.getDeclaredMethod("asScopedParcelState")
            .apply { isAccessible = true }
            .invoke(context.attributionSource) as AutoCloseable
        val result = scoped.use {
            val source = it.javaClass.getDeclaredMethod("getParcel").apply { isAccessible = true }.invoke(it) as Parcel
            val ints = IntArray::class.java
            val any = Any::class.java
            val parcel = Parcel::class.java
            if (Build.VERSION.SDK_INT < 34) {
                type.getDeclaredMethod("native_setup", any, any, ints, int, int, int, int, ints, parcel, long, int)
                    .apply { isAccessible = true }
                    .invoke(record, self, attributes, rates, CHANNELS, 0, ENCODING, bufferSize, session, source, 0L, 0)
            } else {
                // Android 14 added the last parameter, halInputFlags.
                type.getDeclaredMethod("native_setup", any, any, ints, int, int, int, int, ints, parcel, long, int, int)
                    .apply { isAccessible = true }
                    .invoke(record, self, attributes, rates, CHANNELS, 0, ENCODING, bufferSize, session, source, 0L, 0, 0)
            } as Int
        }
        check(result == AudioRecord.SUCCESS) { "native_setup returned $result" }

        set("mSampleRate", rates[0])
        set("mSessionId", session[0])
        set("mState", AudioRecord.STATE_INITIALIZED)
        return record
    }
}
