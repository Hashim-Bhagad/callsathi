package com.callsathi.app.audio

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.Executors

/**
 * Cuts a Proof clip from a dialer recording without re-encoding: MediaExtractor
 * reads the compressed audio samples and MediaMuxer writes the ones in
 * [startUs, endUs) into a new file. AAC goes into MPEG-4 (.m4a), AMR-NB/WB
 * into 3GPP (.3gp). Other codecs (MP3, Opus) return false.
 *
 * Channel `callsathi/audio`, method `cutClip` {source, startUs, endUs, out} -> Boolean.
 */
object AudioClipper {
    const val CHANNEL = "callsathi/audio"
    private const val TAG = "AudioClipper"
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            if (call.method != "cutClip") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val source = call.argument<String>("source")
            val out = call.argument<String>("out")
            val startUs = call.argument<Number>("startUs")?.toLong()
            val endUs = call.argument<Number>("endUs")?.toLong()
            if (source == null || out == null || startUs == null || endUs == null || endUs <= startUs) {
                result.success(false)
                return@setMethodCallHandler
            }
            worker.execute {
                val ok = try {
                    cut(source, startUs, endUs, out)
                } catch (e: Exception) {
                    Log.w(TAG, "cut failed: ${e.javaClass.simpleName}")
                    File(out).delete()
                    false
                }
                main.post { result.success(ok) }
            }
        }
    }

    private fun cut(source: String, startUs: Long, endUs: Long, out: String): Boolean {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(source)
            var track = -1
            var format: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                if (f.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) {
                    track = i
                    format = f
                    break
                }
            }
            if (track < 0 || format == null) return false
            val mime = format.getString(MediaFormat.KEY_MIME) ?: return false
            val container = when (mime) {
                MediaFormat.MIMETYPE_AUDIO_AAC -> MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4
                MediaFormat.MIMETYPE_AUDIO_AMR_NB, MediaFormat.MIMETYPE_AUDIO_AMR_WB ->
                    MediaMuxer.OutputFormat.MUXER_OUTPUT_3GPP
                else -> return false
            }
            extractor.selectTrack(track)
            extractor.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)

            File(out).parentFile?.mkdirs()
            val muxer = MediaMuxer(out, container)
            var wrote = false
            try {
                val outTrack = muxer.addTrack(format)
                muxer.start()
                val size = if (format.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
                    format.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE)
                } else {
                    256 * 1024
                }
                val buffer = ByteBuffer.allocate(size)
                val info = MediaCodec.BufferInfo()
                var firstUs = -1L
                while (true) {
                    info.size = extractor.readSampleData(buffer, 0)
                    if (info.size < 0) break
                    val t = extractor.sampleTime
                    if (t >= endUs) break
                    if (t >= startUs || firstUs >= 0) {
                        if (firstUs < 0) firstUs = t
                        info.offset = 0
                        info.presentationTimeUs = t - firstUs
                        // Every AAC/AMR frame is a sync frame.
                        info.flags = MediaCodec.BUFFER_FLAG_KEY_FRAME
                        muxer.writeSampleData(outTrack, buffer, info)
                        wrote = true
                    }
                    extractor.advance()
                }
                if (wrote) muxer.stop()
            } finally {
                muxer.release()
            }
            if (!wrote) File(out).delete()
            return wrote
        } finally {
            extractor.release()
        }
    }
}
