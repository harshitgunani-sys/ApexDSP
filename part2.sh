set -e
cat << '__EOF__' > app/src/main/java/com/apexdsp/master/dsp/Presets.kt
package com.apexdsp.master.dsp

import kotlin.math.log10
import kotlin.math.max

data class MacroState(
    val spatialWidth: Int = 78,
    val dynamicPunch: Int = 72,
    val vocalLift: Int = 64,
    val fatigueGuard: Int = 58
)

data class MasteringPreset(
    val id: String,
    val name: String,
    val deviceTag: String,
    val summary: String,
    val macros: MacroState,
    val preEqGains: FloatArray,
    val postEqGains: FloatArray,
    val mbcBands: List<MbcBandParams>,
    val limiter: LimiterParams,
    val virtualizerStrength: Short
)

fun interpolateAnchors(centers: FloatArray, anchors: List<Pair<Float, Float>>): FloatArray {
    val sorted = anchors.sortedBy { it.first }
    return FloatArray(centers.size) { idx ->
        val f = centers[idx]
        when {
            f <= sorted.first().first -> sorted.first().second
            f >= sorted.last().first -> sorted.last().second
            else -> {
                var result = 0f
                val logF = log10(f)
                for (i in 0 until sorted.lastIndex) {
                    val (f0, g0) = sorted[i]
                    val (f1, g1) = sorted[i + 1]
                    if (f in f0..f1) {
                        val t = (logF - log10(f0)) / (log10(f1) - log10(f0))
                        val s = t * t * (3f - 2f * t)
                        result = g0 + (g1 - g0) * s
                        break
                    }
                }
                result
            }
        }
    }
}

fun calculateAutoHeadroomDb(state: DspState): Float {
    val maxPre = max(0f, state.preEqGains.maxOrNull() ?: 0f)
    val maxPost = max(
        0f,
        state.postEqGains.indices.maxOfOrNull { state.postEqGains[it] + state.adaptiveOffsets.getOrElse(it) { 0f } } ?: 0f
    )
    val maxMbc = max(0f, state.mbcBands.filter { it.enabled }.maxOfOrNull { it.postGainDb } ?: 0f)
    val combined = (maxPre + maxPost * 0.75f + maxMbc * 0.55f) * 0.85f
    return if (combined <= 0.25f) 0f else (-(combined + 0.5f)).coerceIn(-14f, 0f)
}

val ALL_PRESETS: List<MasteringPreset> = listOf(
    MasteringPreset(
        id = "spatial-cinema",
        name = "Spatial Cinema",
        deviceTag = "Wide Soundstage",
        summary = "Wide spatializer, deep dynamic sub-bass, crisp dialogue MBC, smooth treble.",
        macros = MacroState(78, 72, 64, 58),
        preEqGains = interpolateAnchors(PRE_EQ_CENTERS, listOf(20f to 3.2f, 45f to 3.8f, 80f to 2.2f, 350f to -0.8f, 2800f to 1.8f, 5500f to -0.6f, 20000f to 0.6f)),
        postEqGains = interpolateAnchors(POST_EQ_CENTERS, listOf(31.5f to 1.5f, 63f to 1.0f, 250f to -0.5f, 2000f to 1.2f, 8000f to -0.2f, 16000f to 0.5f)),
        mbcBands = listOf(
            MbcBandParams(110f, -21f, 2.8f, 25f, 160f, 1.8f),
            MbcBandParams(400f, -19f, 2.0f, 22f, 140f, 0.2f),
            MbcBandParams(2500f, -20f, 2.6f, 12f, 115f, 1.4f),
            MbcBandParams(7500f, -23f, 4.0f, 3.5f, 70f, -0.6f),
            MbcBandParams(20000f, -22f, 2.2f, 7f, 95f, 0.4f)
        ),
        limiter = LimiterParams(true, -1.5f, 1.5f, 65f, 16f),
        virtualizerStrength = 780
    ),
    MasteringPreset(
        id = "studio-clarity",
        name = "Studio Clarity (Salnotes Zero)",
        deviceTag = "IEM Reference",
        summary = "-0.6 dB/oct warm tilt Pre-EQ, gentle 3-6 kHz de-esser MBC, Virtualizer off.",
        macros = MacroState(0, 38, 45, 62),
        preEqGains = interpolateAnchors(PRE_EQ_CENTERS, listOf(20f to 2.8f, 100f to 1.4f, 1000f to -0.4f, 4000f to -1.8f, 10000f to -2.0f, 20000f to -2.6f)),
        postEqGains = FloatArray(10),
        mbcBands = listOf(
            MbcBandParams(110f, -16f, 1.6f, 32f, 150f, 0.2f),
            MbcBandParams(400f, -18f, 1.5f, 24f, 130f, 0.0f),
            MbcBandParams(2500f, -18f, 1.6f, 16f, 110f, 0.2f),
            MbcBandParams(7500f, -22f, 3.4f, 4.5f, 80f, -0.5f),
            MbcBandParams(20000f, -19f, 1.6f, 10f, 100f, 0.0f)
        ),
        limiter = LimiterParams(true, -1.0f, 1.0f, 50f, 18f),
        virtualizerStrength = 0
    ),
    MasteringPreset(
        id = "speaker-power",
        name = "Speaker Power (SoundDrum 1)",
        deviceTag = "Small BT Speaker",
        summary = "85 Hz high-pass sub-bass cut to prevent driver distortion, dynamic vocal lift, firm Limiter.",
        macros = MacroState(32, 68, 74, 66),
        preEqGains = interpolateAnchors(PRE_EQ_CENTERS, listOf(20f to -12f, 40f to -11f, 63f to -7.2f, 80f to -3.2f, 140f to 2.2f, 3200f to 2.4f, 20000f to -0.5f)),
        postEqGains = interpolateAnchors(POST_EQ_CENTERS, listOf(31.5f to -2.0f, 125f to 1.2f, 2000f to 1.6f, 16000f to 0.0f)),
        mbcBands = listOf(
            MbcBandParams(110f, -24f, 4.5f, 8f, 90f, -1.2f),
            MbcBandParams(400f, -21f, 3.0f, 14f, 110f, 1.4f),
            MbcBandParams(2500f, -22f, 3.2f, 10f, 95f, 1.8f),
            MbcBandParams(7500f, -24f, 4.4f, 3.0f, 65f, -0.4f),
            MbcBandParams(20000f, -21f, 2.5f, 6f, 85f, 0.6f)
        ),
        limiter = LimiterParams(true, -2.8f, 0.6f, 55f, 20f),
        virtualizerStrength = 320
    ),
    MasteringPreset(
        id = "late-night",
        name = "Late-Night Leveler",
        deviceTag = "Low Volume DRC",
        summary = "Stronger MBC leveling so quiet details remain audible without loud spikes.",
        macros = MacroState(22, 50, 68, 84),
        preEqGains = interpolateAnchors(PRE_EQ_CENTERS, listOf(20f to 2.2f, 50f to 2.5f, 1600f to 1.2f, 5000f to -1.4f, 20000f to -0.8f)),
        postEqGains = interpolateAnchors(POST_EQ_CENTERS, listOf(63f to 1.4f, 2000f to 1.2f, 8000f to -0.8f, 16000f to 0f)),
        mbcBands = listOf(
            MbcBandParams(110f, -27f, 4.0f, 18f, 160f, 2.2f),
            MbcBandParams(400f, -28f, 4.2f, 14f, 140f, 1.8f),
            MbcBandParams(2500f, -29f, 4.5f, 10f, 120f, 2.6f),
            MbcBandParams(7500f, -28f, 6.0f, 2.5f, 70f, -0.8f),
            MbcBandParams(20000f, -27f, 3.8f, 6f, 100f, 1.2f)
        ),
        limiter = LimiterParams(true, -4.2f, 0.8f, 85f, 20f),
        virtualizerStrength = 220
    ),
    MasteringPreset(
        id = "live-stage",
        name = "Live Music Stage",
        deviceTag = "Concert Dynamics",
        summary = "Moderate spatial width + punchy dynamic warmth.",
        macros = MacroState(54, 76, 52, 44),
        preEqGains = interpolateAnchors(PRE_EQ_CENTERS, listOf(20f to 1.8f, 50f to 2.4f, 220f to 1.0f, 2500f to 1.0f, 10000f to 1.4f, 20000f to 0.6f)),
        postEqGains = interpolateAnchors(POST_EQ_CENTERS, listOf(63f to 1.2f, 125f to 0.8f, 8000f to 1.0f, 16000f to 0.8f)),
        mbcBands = listOf(
            MbcBandParams(110f, -20f, 2.5f, 30f, 135f, 1.6f),
            MbcBandParams(400f, -21f, 2.4f, 22f, 120f, 1.0f),
            MbcBandParams(2500f, -19f, 2.1f, 15f, 110f, 0.6f),
            MbcBandParams(7500f, -21f, 3.0f, 5f, 80f, -0.2f),
            MbcBandParams(20000f, -20f, 1.8f, 8f, 95f, 1.0f)
        ),
        limiter = LimiterParams(true, -1.2f, 1.2f, 60f, 14f),
        virtualizerStrength = 540
    )
)
__EOF__
