set -e
cat << '__EOF__' > settings.gradle.kts
pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}
rootProject.name = "ApexDSP"
include(":app")
__EOF__

cat << '__EOF__' > build.gradle.kts
plugins {
    id("com.android.application") version "8.7.3" apply false
    id("org.jetbrains.kotlin.android") version "2.0.21" apply false
    id("org.jetbrains.kotlin.plugin.compose") version "2.0.21" apply false
}
__EOF__

cat << '__EOF__' > gradle.properties
org.gradle.jvmargs=-Xmx2048m -Dfile.encoding=UTF-8
android.useAndroidX=true
kotlin.code.style=official
android.nonTransitiveRClass=true
__EOF__

cat << '__EOF__' > app/build.gradle.kts
plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "com.apexdsp.master"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.apexdsp.master"
        minSdk = 28
        targetSdk = 35
        versionCode = 1
        versionName = "1.0.0"
    }

    buildFeatures {
        compose = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(composeBom)
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material:material-icons-extended")
}
__EOF__

cat << '__EOF__' > app/src/main/AndroidManifest.xml
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK" />
    <uses-permission android:name="android.permission.MODIFY_AUDIO_SETTINGS" />
    <uses-permission android:name="android.permission.POST_NOTIFICATIONS" />
    <uses-permission android:name="android.permission.RECORD_AUDIO" />

    <application
        android:allowBackup="true"
        android:label="ApexDSP"
        android:supportsRtl="true"
        android:theme="@android:style/Theme.Material.NoActionBar">
        <activity
            android:name=".MainActivity"
            android:exported="true"
            android:launchMode="singleTop">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
        <service
            android:name=".dsp.ApexDspService"
            android:exported="false"
            android:foregroundServiceType="mediaPlayback" />
    </application>
</manifest>
__EOF__

cat << '__EOF__' > app/src/main/java/com/apexdsp/master/dsp/WaveletParser.kt
package com.apexdsp.master.dsp

import kotlin.math.log10
import kotlin.math.pow

object WaveletParser {
    fun parseTo31Bands(content: String): FloatArray {
        val eqLine = content.lineSequence()
            .firstOrNull { it.contains("GraphicEQ:", ignoreCase = true) }
            ?: return FloatArray(31)

        val points = eqLine.substringAfter(":").split(";")
            .mapNotNull { token ->
                val parts = token.trim().split(Regex("\\s+"))
                if (parts.size < 2) null
                else {
                    val f = parts[0].toFloatOrNull()
                    val g = parts[1].toFloatOrNull()
                    if (f != null && g != null) f to g.coerceIn(-12f, 12f) else null
                }
            }.sortedBy { it.first }

        if (points.isEmpty()) return FloatArray(31)
        return FloatArray(PRE_EQ_CENTERS.size) { idx ->
            interpolate(points, PRE_EQ_CENTERS[idx])
        }
    }

    fun export127Bands(gains31: FloatArray): String {
        val src = PRE_EQ_CENTERS.mapIndexed { i, f -> f to gains31.getOrElse(i) { 0f } }
        val pairs = (0 until 127).map { i ->
            val freq = 20.0 * (20000.0 / 20.0).pow(i / 126.0)
            val gain = interpolate(src, freq.toFloat())
            "%.1f %.1f".format(freq, gain)
        }
        return "GraphicEQ: " + pairs.joinToString("; ")
    }

    private fun interpolate(points: List<Pair<Float, Float>>, targetHz: Float): Float {
        if (targetHz <= points.first().first) return points.first().second
        if (targetHz >= points.last().first) return points.last().second
        val logT = log10(targetHz)
        for (i in 0 until points.lastIndex) {
            val (f0, g0) = points[i]
            val (f1, g1) = points[i + 1]
            if (targetHz in f0..f1) {
                val t = (logT - log10(f0)) / (log10(f1) - log10(f0))
                return (g0 + (g1 - g0) * t).coerceIn(-12f, 12f)
            }
        }
        return 0f
    }
}
__EOF__
