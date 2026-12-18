package com.kumaflow.app

import android.media.audiofx.Visualizer
import android.os.SystemClock
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.Result
import kotlin.math.hypot
import kotlin.math.sqrt

/**
 * Real audio reactivity for the "My Wave" V3 shader.
 *
 * Dart passes the live just_audio/ExoPlayer audio session id
 * (`AudioPlayer.androidAudioSessionId`). Android's audiofx Visualizer attaches
 * to that session and computes normalized low/mid/high bands from the live
 * FFT + RMS level from the waveform (fallback if FFT is silent on an OEM).
 * If the session-specific capture yields no data (some Samsung players), we
 * retry on the global output mix (session 0).
 */
class AudioVisualizerPlugin : MethodChannel.MethodCallHandler {

    companion object {
        private const val TAG = "AudioVisualizer"
        private const val METHOD_CHANNEL = "com.kumaflow.app/audio_visualizer"

        @JvmStatic
        fun registerWith(flutterEngine: FlutterEngine) {
            val channel = MethodChannel(
                flutterEngine.dartExecutor.binaryMessenger,
                METHOD_CHANNEL
            )
            channel.setMethodCallHandler(AudioVisualizerPlugin())
            Log.d(TAG, "AudioVisualizerPlugin registered")
        }
    }

    private var visualizer: Visualizer? = null
    private var boundSession: Int = -1
    private var usingGlobal: Boolean = false
    private var globalTried: Boolean = false
    private var attachedAt: Long = 0L
    private var lastLog: Long = 0L

    @Volatile private var bass: Double = 0.0
    @Volatile private var mid: Double = 0.0
    @Volatile private var scream: Double = 0.0
    @Volatile private var waveRms: Double = 0.0
    @Volatile private var hadData: Boolean = false

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "sample" -> {
                val session = call.argument<Number>("sessionId")?.toInt() ?: 0
                ensureVisualizer(session)
                val v = visualizer
                if (v != null && !usingGlobal && !globalTried &&
                    SystemClock.elapsedRealtime() - attachedAt > 2000L && !hadData
                ) {
                    globalTried = true
                    Log.d(TAG, "no FFT/waveform data on session=$session, retry on global mix")
                    attach(0, true)
                }
                result.success(
                    mapOf(
                        "ok" to (visualizer != null),
                        "bass" to bass,
                        "mid" to mid,
                        "scream" to scream,
                        "wave" to waveRms
                    )
                )
            }
            "release" -> {
                releaseVisualizer()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun ensureVisualizer(session: Int) {
        if (session <= 0) return
        val v = visualizer
        if (v != null) {
            if (usingGlobal) return
            if (boundSession == session) return
        }
        globalTried = false
        attach(session, false)
    }

    private fun attach(sessionId: Int, global: Boolean) {
        releaseVisualizer()
        try {
            val v = if (global) Visualizer(0) else Visualizer(sessionId)
            val range = Visualizer.getCaptureSizeRange()
            var size = Integer.highestOneBit(range[1].coerceAtMost(1024))
            if (size < range[0]) size = range[0]
            v.captureSize = size
            val rate = Visualizer.getMaxCaptureRate()
            val listener = object : Visualizer.OnDataCaptureListener {
                override fun onWaveFormDataCapture(
                    visualizer: Visualizer?,
                    waveform: ByteArray?,
                    samplingRate: Int
                ) {
                    if (waveform == null || waveform.isEmpty()) return
                    var sum = 0.0
                    for (b in waveform) {
                        // 8-bit unsigned PCM: silence = 128.
                        val s = ((b.toInt() and 0xFF) - 128) / 128.0
                        sum += s * s
                    }
                    val rms = sqrt(sum / waveform.size)
                    waveRms = rms
                    if (rms > 0.0005) hadData = true
                }

                override fun onFftDataCapture(
                    visualizer: Visualizer?,
                    fft: ByteArray?,
                    samplingRate: Int
                ) {
                    if (fft == null || samplingRate <= 0 || fft.size < 4) return
                    var maxAbs = 0
                    for (b in fft) {
                        val a = if (b < 0) -b.toInt() else b.toInt()
                        if (a > maxAbs) maxAbs = a
                    }
                    if (maxAbs == 0) {
                        bass = 0.0
                        mid = 0.0
                        scream = 0.0
                    } else {
                        hadData = true
                        val bins = fft.size / 2
                        // onFftDataCapture отдаёт samplingRate в миллигерцах
                        // (44100000), а не в Гц — иначе все бины улетали >8кГц
                        // и bass/mid/scream были нулевыми.
                        val srHz = if (samplingRate > 200000) {
                            samplingRate / 1000.0
                        } else {
                            samplingRate.toDouble()
                        }
                        val binHz = srHz / fft.size.toDouble()
                        var bSum = 0.0
                        var bCnt = 0
                        var mSum = 0.0
                        var mCnt = 0
                        var sMax = 0.0
                        for (i in 1 until bins) {
                            val freq = i * binHz
                            val re = fft[2 * i].toDouble()
                            val im = fft[2 * i + 1].toDouble()
                            val mag = hypot(re, im) / 127.0
                            when {
                                freq < 150.0 -> {
                                    bSum += mag
                                    bCnt++
                                }
                                freq < 2000.0 -> {
                                    mSum += mag
                                    mCnt++
                                }
                                freq < 8000.0 -> {
                                    if (mag > sMax) sMax = mag
                                }
                            }
                        }
                        val bRaw = if (bCnt > 0) bSum / bCnt else 0.0
                        val mRaw = if (mCnt > 0) mSum / mCnt else 0.0
                        bass = (bRaw * 1.8).coerceIn(0.0, 1.0)
                        mid = (mRaw * 2.4).coerceIn(0.0, 1.0)
                        scream = (sMax * 1.6).coerceIn(0.0, 1.0)
                    }
                    val t = SystemClock.elapsedRealtime()
                    if (t - lastLog > 2000L) {
                        lastLog = t
                        Log.d(
                            TAG,
                            String.format(
                                "b=%.2f m=%.2f s=%.2f wave=%.3f fftMax=%d global=%s",
                                bass, mid, scream, waveRms, maxAbs, global
                            )
                        )
                    }
                }
            }
            val rc = v.setDataCaptureListener(listener, rate, true, true)
            if (rc != Visualizer.SUCCESS) {
                v.release()
                Log.w(TAG, "setDataCaptureListener failed: rc=$rc")
                return
            }
            v.enabled = true
            visualizer = v
            boundSession = sessionId
            usingGlobal = global
            attachedAt = SystemClock.elapsedRealtime()
            hadData = false
            Log.d(TAG, "attached session=$sessionId global=$global size=$size rate=$rate")
        } catch (e: Throwable) {
            Log.w(TAG, "init failed (global=$global): ${e.message}")
            releaseVisualizer()
        }
    }

    private fun releaseVisualizer() {
        try {
            visualizer?.enabled = false
            visualizer?.release()
        } catch (_: Exception) {
        }
        visualizer = null
        boundSession = -1
        usingGlobal = false
        bass = 0.0
        mid = 0.0
        scream = 0.0
        waveRms = 0.0
        hadData = false
    }
}
