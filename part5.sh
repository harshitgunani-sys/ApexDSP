set -e
cat << '__EOF__' > app/src/main/java/com/apexdsp/master/MainActivity.kt
package com.apexdsp.master

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.media.AudioManager
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.apexdsp.master.audio.CalibrationManager
import com.apexdsp.master.dsp.*
import kotlinx.coroutines.launch

private val Obsidian = Color(0xFF0A0B0D)
private val Panel = Color(0xFF121418)
private val Hairline = Color(0xFF232730)
private val AmberDsp = Color(0xFFF5A623)
private val CyanRef = Color(0xFF38BDF8)

class MainActivity : ComponentActivity() {
    private var dspService: ApexDspService? = null
    private var bound = false
    private var player: MediaPlayer? = null
    private var playerEngine: ApexDspEngine? = null

    private var dspState by mutableStateOf(
        ALL_PRESETS[0].let { p ->
            DspState(false, true, 0f, p.preEqGains.copyOf(), p.postEqGains.copyOf(), FloatArray(10), p.mbcBands, p.limiter, p.virtualizerStrength)
        }
    )
    private var statusLine by mutableStateOf("Standby — Open Spotify/YT Music or use Tab 5 Player")
    private var activePresetId by mutableStateOf(ALL_PRESETS[0].id)
    private var macroState by mutableStateOf(ALL_PRESETS[0].macros)

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            val svc = (service as ApexDspService.LocalBinder).getService()
            dspService = svc
            bound = true
            svc.updateState(dspState)
            statusLine = svc.latestSessionSummary()
            svc.activeStatusListener = { statusLine = it }
        }
        override fun onServiceDisconnected(name: ComponentName?) {
            dspService = null
            bound = false
        }
    }

    private val notifPerm = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) startAndBindService()
    }
    private val micPerm = registerForActivityResult(ActivityResultContracts.RequestPermission()) { }

    private val openWavelet = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        uri ?: return@registerForActivityResult
        contentResolver.openInputStream(uri)?.bufferedReader()?.use { reader ->
            val mapped = WaveletParser.parseTo31Bands(reader.readText())
            updateDsp(dspState.copy(preEqGains = mapped))
        }
    }
    private val saveWavelet = registerForActivityResult(ActivityResultContracts.CreateDocument("text/plain")) { uri: Uri? ->
        uri ?: return@registerForActivityResult
        contentResolver.openOutputStream(uri)?.bufferedWriter()?.use { writer ->
            writer.write(WaveletParser.export127Bands(dspState.preEqGains))
        }
    }
    private val openAudioFile = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        uri ?: return@registerForActivityResult
        try {
            playerEngine?.release()
            player?.release()
            player = MediaPlayer.create(this, uri)?.apply {
                playerEngine = ApexDspEngine(audioSessionId, "ApexDSP Player").also { it.attach(dspState) }
                start()
            }
            statusLine = "Attached to ApexDSP Player (Session ${player?.audioSessionId})"
        } catch (_: Throwable) {}
    }

    private fun startAndBindService() {
        val intent = Intent(this, ApexDspService::class.java)
        startForegroundService(intent)
        bindService(intent, connection, Context.BIND_AUTO_CREATE)
    }

    private fun updateDsp(next: DspState) {
        dspState = next
        dspService?.updateState(next)
        playerEngine?.apply(next)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            MaterialTheme(colorScheme = darkColorScheme(background = Obsidian, surface = Panel, primary = AmberDsp)) {
                var selectedTab by remember { mutableIntStateOf(0) }
                val scope = rememberCoroutineScope()
                var showPreEq by remember { mutableStateOf(true) }
                var proControls by remember { mutableStateOf(false) }
                var calProgress by remember { mutableFloatStateOf(0f) }
                var measuredCurve by remember { mutableStateOf(FloatArray(31) { -20f }) }
                var legacyMix by remember { mutableStateOf(false) }

                val tabs = listOf(
                    "Modes" to Icons.Rounded.Tune,
                    "EQ" to Icons.Rounded.GraphicEq,
                    "Dynamics" to Icons.Rounded.Equalizer,
                    "Mic Cal" to Icons.Rounded.Mic,
                    "Player" to Icons.Rounded.PlayArrow
                )

                Scaffold(
                    containerColor = Obsidian,
                    bottomBar = {
                        NavigationBar(containerColor = Panel) {
                            tabs.forEachIndexed { idx, (label, icon) ->
                                NavigationBarItem(
                                    selected = selectedTab == idx,
                                    onClick = { selectedTab = idx },
                                    icon = { Icon(icon, contentDescription = label) },
                                    label = { Text(label) }
                                )
                            }
                        }
                    }
                ) { padding ->
                    Column(
                        modifier = Modifier.fillMaxSize().background(Obsidian).padding(padding).padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                            Text("ApexDSP", color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.Bold)
                            Button(
                                onClick = { updateDsp(dspState.copy(masterBypass = !dspState.masterBypass)) },
                                colors = ButtonDefaults.buttonColors(containerColor = if (dspState.masterBypass) Hairline else AmberDsp)
                            ) {
                                Text(if (dspState.masterBypass) "Bypassed" else "DSP Active", color = if (dspState.masterBypass) Color.White else Obsidian)
                            }
                        }

                        when (selectedTab) {
                            0 -> LazyColumn(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                item { Text(statusLine, color = Color.Gray, fontSize = 12.sp) }
                                items(ALL_PRESETS) { preset ->
                                    val active = preset.id == activePresetId
                                    Column(
                                        Modifier.fillMaxWidth()
                                            .background(Panel, RoundedCornerShape(12.dp))
                                            .border(1.dp, if (active) AmberDsp else Hairline, RoundedCornerShape(12.dp))
                                            .clickable {
                                                activePresetId = preset.id
                                                macroState = preset.macros
                                                updateDsp(dspState.copy(preEqGains = preset.preEqGains.copyOf(), postEqGains = preset.postEqGains.copyOf(), mbcBands = preset.mbcBands, limiter = preset.limiter, virtualizerStrength = preset.virtualizerStrength))
                                            }
                                            .padding(14.dp)
                                    ) {
                                        Text(preset.name, color = Color.White, fontWeight = FontWeight.SemiBold)
                                        Text(preset.summary, color = Color.Gray, fontSize = 12.sp)
                                    }
                                }
                                item {
                                    Text("Spatial Width: ${macroState.spatialWidth}%", color = Color.White, fontSize = 13.sp)
                                    Slider(
                                        value = macroState.spatialWidth.toFloat(),
                                        onValueChange = {
                                            val v = it.toInt()
                                            macroState = macroState.copy(spatialWidth = v)
                                            updateDsp(dspState.copy(virtualizerStrength = (v * 10).toShort()))
                                        },
                                        valueRange = 0f..100f
                                    )
                                }
                            }
                            1 -> Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                Text("Keep Motorola's built-in Dolby Atmos OFF when using ApexDSP to prevent phase smearing and double-processing.", color = AmberDsp, fontSize = 12.sp)
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    FilterChip(selected = showPreEq, onClick = { showPreEq = true }, label = { Text("Pre-EQ (31)") })
                                    FilterChip(selected = !showPreEq, onClick = { showPreEq = false }, label = { Text("Post-EQ (10)") })
                                }
                                EqCurveCanvas(if (showPreEq) dspState.preEqGains else dspState.postEqGains, AmberDsp)
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    Button(onClick = { openWavelet.launch(arrayOf("text/plain")) }) { Text("Import Wavelet .txt") }
                                    OutlinedButton(onClick = { saveWavelet.launch("ApexDSP-Wavelet.txt") }) { Text("Export .txt") }
                                }
                            }
                            2 -> LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                item {
                                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                                        Text("5-Band Multi-Band Compressor", color = Color.White, fontWeight = FontWeight.SemiBold)
                                        TextButton(onClick = { proControls = !proControls }) { Text(if (proControls) "Hide Pro" else "Pro Controls") }
                                    }
                                }
                                items(dspState.mbcBands.size) { i ->
                                    val band = dspState.mbcBands[i]
                                    Column(Modifier.fillMaxWidth().background(Panel, RoundedCornerShape(10.dp)).border(1.dp, Hairline, RoundedCornerShape(10.dp)).padding(12.dp)) {
                                        Text("Band ${i + 1} · up to ${band.cutoffHz.toInt()} Hz (${band.thresholdDb} dB, ${band.ratio}:1)", color = Color.White, fontSize = 13.sp)
                                        Slider(
                                            value = band.postGainDb,
                                            onValueChange = { g ->
                                                val next = dspState.mbcBands.toMutableList()
                                                next[i] = band.copy(postGainDb = g)
                                                updateDsp(dspState.copy(mbcBands = next))
                                            },
                                            valueRange = -6f..6f
                                        )
                                    }
                                }
                                item {
                                    Text("Limiter Threshold: %.1f dB".format(dspState.limiter.thresholdDb), color = Color.White)
                                    Slider(value = dspState.limiter.thresholdDb, onValueChange = { updateDsp(dspState.copy(limiter = dspState.limiter.copy(thresholdDb = it))) }, valueRange = -18f..0f)
                                }
                            }
                            3 -> Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                                Text("For Speakers like SoundDrum 1 — not IEMs. Hold phone at listening spot.", color = CyanRef, fontSize = 12.sp)
                                EqCurveCanvas(measuredCurve, CyanRef)
                                Button(onClick = {
                                    micPerm.launch(Manifest.permission.RECORD_AUDIO)
                                    scope.launch {
                                        val (measured, corr) = CalibrationManager.runFiveSecondPinkNoiseSweep(this@MainActivity, true) { p, curve ->
                                            runOnUiThread {
                                                calProgress = p
                                                measuredCurve = curve
                                            }
                                        }
                                        measuredCurve = measured
                                        updateDsp(dspState.copy(preEqGains = corr))
                                    }
                                }) { Text(if (calProgress in 0.01f..0.99f) "Calibrating ${(calProgress * 100).toInt()}%" else "Start 5s Room Calibration") }
                            }
                            4 -> Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                Button(onClick = { openAudioFile.launch(arrayOf("audio/*")) }) { Text("Open FLAC / WAV / MP3") }
                                Button(onClick = {
                                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) notifPerm.launch(Manifest.permission.POST_NOTIFICATIONS)
                                    else startAndBindService()
                                }) { Text("Enable Background Session Engine") }
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Checkbox(checked = legacyMix, onCheckedChange = { legacyMix = it; dspService?.setLegacyGlobalMix(it) })
                                    Text("Legacy Global Mix (Session 0)", color = Color.White)
                                }
                                val devices = getSystemService(AudioManager::class.java).getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                                Text("Connected Outputs (${devices.size})", color = Color.Gray, fontSize = 12.sp)
                                devices.forEach { d ->
                                    Text("${d.productName} · ${d.sampleRates.joinToString()} Hz", color = Color.White, fontSize = 12.sp)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    override fun onDestroy() {
        if (bound) unbindService(connection)
        playerEngine?.release()
        player?.release()
        super.onDestroy()
    }
}

@Composable
private fun EqCurveCanvas(values: FloatArray, lineColor: Color) {
    Canvas(Modifier.fillMaxWidth().height(180.dp).background(Panel, RoundedCornerShape(10.dp)).border(1.dp, Hairline, RoundedCornerShape(10.dp)).padding(12.dp)) {
        if (values.isEmpty()) return@Canvas
        val path = Path()
        values.forEachIndexed { idx, v ->
            val x = (idx.toFloat() / (values.lastIndex.coerceAtLeast(1))) * size.width
            val y = ((12f - v.coerceIn(-12f, 12f)) / 24f) * size.height
            if (idx == 0) path.moveTo(x, y) else path.lineTo(x, y)
        }
        drawLine(Hairline, Offset(0f, size.height / 2f), Offset(size.width, size.height / 2f), strokeWidth = 2f)
        drawPath(path, lineColor, style = Stroke(width = 4f))
    }
}
__EOF__
