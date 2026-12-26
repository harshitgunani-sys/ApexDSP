set -e
cat << '__EOF__' > app/src/main/java/com/apexdsp/master/dsp/ApexDspService.kt
package com.apexdsp.master.dsp

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.audiofx.AudioEffect
import android.os.Binder
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList

class ApexDspService : Service() {
    private val binder = LocalBinder()
    private val engines = ConcurrentHashMap<Int, ApexDspEngine>()
    private var legacySession0: ApexDspEngine? = null
    private var currentState = DspState()

    val eventLog = CopyOnWriteArrayList<String>()
    var activeStatusListener: ((String) -> Unit)? = null

    inner class LocalBinder : Binder() {
        fun getService(): ApexDspService = this@ApexDspService
    }

    private fun log(msg: String) {
        eventLog.add(0, msg)
        if (eventLog.size > 40) eventLog.removeAt(eventLog.lastIndex)
        activeStatusListener?.invoke(latestSessionSummary())
    }

    fun latestSessionSummary(): String {
        val last = engines.values.firstOrNull()
        return when {
            last != null -> "Attached to ${last.packageName} (Session ${last.audioSessionId})"
            legacySession0 != null -> "Attached to Legacy Global Mix (Session 0)"
            else -> "Standby — Open Spotify/YT Music or use Tab 5 Player"
        }
    }

    private val sessionReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val action = intent?.action ?: return
            val sessionId = intent.getIntExtra(AudioEffect.EXTRA_AUDIO_SESSION, -1)
            val pkg = intent.getStringExtra(AudioEffect.EXTRA_PACKAGE_NAME) ?: "External Player"
            if (sessionId <= 0) return

            when (action) {
                AudioEffect.ACTION_OPEN_AUDIO_EFFECT_CONTROL_SESSION -> {
                    val engine = ApexDspEngine(sessionId, pkg)
                    val ok = engine.attach(currentState)
                    if (ok) {
                        engines[sessionId]?.release()
                        engines[sessionId] = engine
                    }
                    log("OPEN $pkg (session=$sessionId) -> ${engine.initStatus}")
                }
                AudioEffect.ACTION_CLOSE_AUDIO_EFFECT_CONTROL_SESSION -> {
                    engines.remove(sessionId)?.release()
                    log("CLOSE $pkg (session=$sessionId)")
                }
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        startForegroundNotification()
        val filter = IntentFilter().apply {
            addAction(AudioEffect.ACTION_OPEN_AUDIO_EFFECT_CONTROL_SESSION)
            addAction(AudioEffect.ACTION_CLOSE_AUDIO_EFFECT_CONTROL_SESSION)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(sessionReceiver, filter, Context.RECEIVER_EXPORTED)
        } else {
            registerReceiver(sessionReceiver, filter)
        }
        log("ApexDspService started (mediaPlayback foreground)")
    }

    fun setLegacyGlobalMix(enabled: Boolean) {
        if (enabled && legacySession0 == null) {
            try {
                val eng = ApexDspEngine(0, "Legacy Global Mix")
                if (eng.attach(currentState)) legacySession0 = eng
                log("Legacy Session 0 -> ${eng.initStatus}")
            } catch (t: Throwable) {
                legacySession0 = null
                log("Legacy Session 0 unsupported: ${t.javaClass.simpleName}")
            }
        } else if (!enabled) {
            legacySession0?.release()
            legacySession0 = null
            log("Legacy Session 0 disabled")
        }
    }

    fun updateState(state: DspState) {
        currentState = state
        engines.values.forEach { it.apply(state) }
        legacySession0?.apply(state)
    }

    private fun startForegroundNotification() {
        val channelId = "apexdsp_engine"
        val mgr = getSystemService(NotificationManager::class.java)
        mgr.createNotificationChannel(
            NotificationChannel(channelId, "ApexDSP Engine", NotificationManager.IMPORTANCE_LOW)
        )
        val notification = NotificationCompat.Builder(this, channelId)
            .setContentTitle("ApexDSP Active")
            .setContentText("5-stage offline mastering engine running")
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setOngoing(true)
            .build()
        startForeground(1001, notification)
    }

    override fun onBind(intent: Intent?): IBinder = binder

    override fun onDestroy() {
        try { unregisterReceiver(sessionReceiver) } catch (_: Throwable) {}
        engines.values.forEach { it.release() }
        engines.clear()
        legacySession0?.release()
        super.onDestroy()
    }
}
__EOF__

cat << '__EOF__' > app/src/main/java/com/apexdsp/master/audio/CalibrationManager.kt
package com.apexdsp.master.audio

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import com.apexdsp.master.dsp.PRE_EQ_CENTERS
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlin.math.log2
import kotlin.random.Random

object CalibrationManager {
    suspend fun runFiveSecondPinkNoiseSweep(
        context: Context,
        protectSubBassBelow80Hz: Boolean,
        onProgress: (Float, FloatArray) -> Unit
    ): Pair<FloatArray, FloatArray> = withContext(Dispatchers.Default) {
        val sampleRate = 48000
        val totalSamples = sampleRate * 5
        val pinkBuffer = ShortArray(totalSamples)
        var b0 = 0.0; var b1 = 0.0; var b2 = 0.0; var b3 = 0.0; var b4 = 0.0; var b5 = 0.0; var b6 = 0.0
        for (i in 0 until totalSamples) {
            val white = Random.nextDouble(-1.0, 1.0)
            b0 = 0.99886 * b0 + white * 0.0555179
            b1 = 0.99332 * b1 + white * 0.0750759
            b2 = 0.96900 * b2 + white * 0.1538520
            b3 = 0.86650 * b3 + white * 0.3104856
            b4 = 0.55000 * b4 + white * 0.5329522
            b5 = -0.7616 * b5 - white * 0.0168980
            val pink = (b0 + b1 + b2 + b3 + b4 + b5 + b6 + white * 0.5362) * 0.05
            b6 = white * 0.115926
            pinkBuffer[i] = (pink.coerceIn(-0.6, 0.6) * Short.MAX_VALUE).toInt().toShort()
        }

        val track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setSampleRate(sampleRate)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .build()
            )
            .setBufferSizeInBytes(pinkBuffer.size * 2)
            .setTransferMode(AudioTrack.MODE_STATIC)
            .build()

        val recorder = FftAnalyzer.createBuiltInMicRecorder(context, sampleRate)
        val measured = FloatArray(31) { -22f }
        try {
            track.write(pinkBuffer, 0, pinkBuffer.size)
            track.play()
            recorder?.startRecording()
            val pcm = ShortArray(FftAnalyzer.FFT_SIZE)
            val steps = 20
            for (s in 1..steps) {
                recorder?.read(pcm, 0, pcm.size)
                val spec = FftAnalyzer.computeSpectrumDb(pcm)
                val binHz = sampleRate.toDouble() / FftAnalyzer.FFT_SIZE
                for (b in 0 until 31) {
                    val k = (PRE_EQ_CENTERS[b].toDouble() / binHz).toInt().coerceIn(1, spec.lastIndex)
                    measured[b] = (measured[b] * 0.6f) + (spec[k].toFloat() * 0.4f)
                }
                onProgress(s.toFloat() / steps, measured.copyOf())
                delay(250)
            }
        } catch (_: Throwable) {
        } finally {
            try { recorder?.stop(); recorder?.release() } catch (_: Throwable) {}
            try { track.stop(); track.release() } catch (_: Throwable) {}
        }

        val midRef = measured.slice(14..21).average().toFloat()
        val correction = FloatArray(31) { idx ->
            val freq = PRE_EQ_CENTERS[idx]
            val target = -0.6f * log2((freq / 1000f).toDouble()).toFloat()
            var corr = ((target - (measured[idx] - midRef)) * 0.75f).coerceIn(-6f, 5f)
            if (protectSubBassBelow80Hz && freq < 80f) corr = corr.coerceAtMost(0f)
            corr
        }
        measured to correction
    }
}
__EOF__
