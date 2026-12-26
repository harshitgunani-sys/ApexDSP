set -e
cat << '__EOF__' > app/src/main/java/com/apexdsp/master/dsp/ApexDspEngine.kt
package com.apexdsp.master.dsp

import android.media.audiofx.DynamicsProcessing
import android.media.audiofx.Virtualizer
import android.util.Log
import kotlin.math.sqrt

data class MbcBandParams(
    val cutoffHz: Float,
    val thresholdDb: Float,
    val ratio: Float,
    val attackMs: Float,
    val releaseMs: Float,
    val postGainDb: Float,
    val enabled: Boolean = true
)

data class LimiterParams(
    val enabled: Boolean = true,
    val thresholdDb: Float = -1.5f,
    val attackMs: Float = 1.5f,
    val releaseMs: Float = 65f,
    val ratio: Float = 16f
)

data class DspState(
    val masterBypass: Boolean = false,
    val autoHeadroom: Boolean = true,
    val manualPreAmpDb: Float = 0f,
    val preEqGains: FloatArray = FloatArray(31),
    val postEqGains: FloatArray = FloatArray(10),
    val adaptiveOffsets: FloatArray = FloatArray(10),
    val mbcBands: List<MbcBandParams> = defaultMbcBands(),
    val limiter: LimiterParams = LimiterParams(),
    val virtualizerStrength: Short = 0
)

fun computeUpperEdgeCutoffs(centers: FloatArray, maxHz: Float = 20000f): FloatArray {
    return FloatArray(centers.size) { idx ->
        if (idx == centers.lastIndex) maxHz
        else sqrt(centers[idx] * centers[idx + 1]).coerceAtMost(maxHz)
    }
}

val PRE_EQ_CENTERS = floatArrayOf(
    20f, 25f, 31.5f, 40f, 50f, 63f, 80f, 100f, 125f, 160f,
    200f, 250f, 315f, 400f, 500f, 630f, 800f, 1000f, 1250f, 1600f,
    2000f, 2500f, 3150f, 4000f, 5000f, 6300f, 8000f, 10000f, 12500f, 16000f, 20000f
)
val POST_EQ_CENTERS = floatArrayOf(
    31.5f, 63f, 125f, 250f, 500f, 1000f, 2000f, 4000f, 8000f, 16000f
)

fun defaultMbcBands(): List<MbcBandParams> = listOf(
    MbcBandParams(110f, -18f, 2.2f, 28f, 140f, 0.5f),
    MbcBandParams(400f, -20f, 2.0f, 20f, 130f, 0.0f),
    MbcBandParams(2500f, -19f, 2.3f, 14f, 110f, 0.5f),
    MbcBandParams(7500f, -22f, 3.8f, 4f, 75f, -0.3f),
    MbcBandParams(20000f, -21f, 2.0f, 8f, 95f, 0.3f)
)

class ApexDspEngine(val audioSessionId: Int, val packageName: String) {
    private var dp: DynamicsProcessing? = null
    private var virtualizer: Virtualizer? = null
    private val preCutoffs = computeUpperEdgeCutoffs(PRE_EQ_CENTERS)
    private val postCutoffs = computeUpperEdgeCutoffs(POST_EQ_CENTERS)

    var initStatus: String = "Pending"
        private set

    fun attach(state: DspState): Boolean {
        return try {
            val config = DynamicsProcessing.Config.Builder(
                DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION,
                2,
                true, 31,
                true, 5,
                true, 10,
                true
            ).build()

            val processor = DynamicsProcessing(0, audioSessionId, config)
            dp = processor
            processor.enabled = !state.masterBypass

            try {
                virtualizer = Virtualizer(0, audioSessionId).also { v ->
                    if (v.hasControl()) {
                        v.enabled = !state.masterBypass && state.virtualizerStrength > 0
                    }
                }
            } catch (t: Throwable) {
                Log.w("ApexDSP", "Virtualizer unsupported on session $audioSessionId: ${t.message}")
            }

            apply(state)
            initStatus = "Attached ($packageName · Session $audioSessionId)"
            true
        } catch (t: Throwable) {
            initStatus = "Fallback: ${t.javaClass.simpleName}"
            Log.e("ApexDSP", "DynamicsProcessing failed on session $audioSessionId", t)
            false
        }
    }

    fun apply(state: DspState) {
        val processor = dp ?: return
        try {
            processor.enabled = !state.masterBypass
            val gainDb = if (state.autoHeadroom) calculateAutoHeadroomDb(state) else state.manualPreAmpDb
            processor.setInputGainAllChannelsTo(gainDb.coerceIn(-16f, 6f))

            for (i in 0 until 31) {
                val band = DynamicsProcessing.EqBand(true, preCutoffs[i], state.preEqGains[i].coerceIn(-12f, 12f))
                processor.setPreEqBandAllChannelsTo(i, band)
            }

            state.mbcBands.forEachIndexed { i, p ->
                val band = DynamicsProcessing.MbcBand(
                    p.enabled, p.cutoffHz, p.attackMs, p.releaseMs,
                    p.ratio, p.thresholdDb, 6f, -60f, 1f, 0f, p.postGainDb
                )
                processor.setMbcBandAllChannelsTo(i, band)
            }

            for (i in 0 until 10) {
                val combined = (state.postEqGains[i] + state.adaptiveOffsets[i]).coerceIn(-12f, 12f)
                val band = DynamicsProcessing.EqBand(true, postCutoffs[i], combined)
                processor.setPostEqBandAllChannelsTo(i, band)
            }

            val lim = state.limiter
            val limiter = DynamicsProcessing.Limiter(
                true, lim.enabled, 0, lim.attackMs, lim.releaseMs, lim.ratio, lim.thresholdDb, 0f
            )
            processor.setLimiterAllChannelsTo(limiter)

            virtualizer?.let { v ->
                if (v.hasControl() && v.strengthSupported) {
                    v.setStrength(state.virtualizerStrength.toInt().coerceIn(0, 1000).toShort())
                    v.enabled = !state.masterBypass && state.virtualizerStrength > 0
                }
            }
        } catch (t: Throwable) {
            Log.w("ApexDSP", "Apply DSP error: ${t.message}")
        }
    }

    fun release() {
        try { dp?.release() } catch (_: Throwable) {}
        try { virtualizer?.release() } catch (_: Throwable) {}
        dp = null
        virtualizer = null
    }
}
__EOF__

cat << '__EOF__' > app/src/main/java/com/apexdsp/master/audio/FftAnalyzer.kt
package com.apexdsp.master.audio

import android.content.Context
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.log10
import kotlin.math.sin

object FftAnalyzer {
    const val FFT_SIZE = 4096
    private val hannWindow = DoubleArray(FFT_SIZE) { i ->
        0.5 * (1.0 - cos(2.0 * PI * i / (FFT_SIZE - 1)))
    }

    fun radix2Fft(real: DoubleArray, imag: DoubleArray) {
        val n = real.size
        var j = 0
        for (i in 1 until n) {
            var bit = n shr 1
            while ((j and bit) != 0) {
                j = j xor bit
                bit = bit shr 1
            }
            j = j xor bit
            if (i < j) {
                val tr = real[i]; real[i] = real[j]; real[j] = tr
                val ti = imag[i]; imag[i] = imag[j]; imag[j] = ti
            }
        }
        var len = 2
        while (len <= n) {
            val half = len shr 1
            val angle = -2.0 * PI / len
            val wCos = cos(angle)
            val wSin = sin(angle)
            var i = 0
            while (i < n) {
                var c = 1.0; var s = 0.0
                for (k in 0 until half) {
                    val even = i + k
                    val odd = even + half
                    val tR = c * real[odd] - s * imag[odd]
                    val tI = c * imag[odd] + s * real[odd]
                    real[odd] = real[even] - tR
                    imag[odd] = imag[even] - tI
                    real[even] += tR
                    imag[even] += tI
                    val nC = c * wCos - s * wSin
                    s = c * wSin + s * wCos
                    c = nC
                }
                i += len
            }
            len = len shl 1
        }
    }

    fun createBuiltInMicRecorder(context: Context, sampleRate: Int = 48000): AudioRecord? {
        val minBuf = AudioRecord.getMinBufferSize(
            sampleRate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT
        ).coerceAtLeast(FFT_SIZE * 2)

        val sources = intArrayOf(MediaRecorder.AudioSource.UNPROCESSED, MediaRecorder.AudioSource.MIC)
        val audioMgr = context.getSystemService(AudioManager::class.java)
        val builtInMic = audioMgr.getDevices(AudioManager.GET_DEVICES_INPUTS)
            .firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_MIC }

        for (src in sources) {
            try {
                val rec = AudioRecord(src, sampleRate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, minBuf)
                if (rec.state == AudioRecord.STATE_INITIALIZED) {
                    builtInMic?.let { rec.setPreferredDevice(it) }
                    return rec
                }
                rec.release()
            } catch (_: Throwable) {}
        }
        return null
    }

    fun computeSpectrumDb(pcm: ShortArray): DoubleArray {
        val real = DoubleArray(FFT_SIZE)
        val imag = DoubleArray(FFT_SIZE)
        val n = minOf(pcm.size, FFT_SIZE)
        for (i in 0 until n) real[i] = (pcm[i] / 32768.0) * hannWindow[i]
        radix2Fft(real, imag)
        val half = FFT_SIZE / 2
        val norm = FFT_SIZE * 0.25
        return DoubleArray(half) { k ->
            20.0 * log10((hypot(real[k], imag[k]) / norm).coerceAtLeast(1e-6))
        }
    }
}
__EOF__
