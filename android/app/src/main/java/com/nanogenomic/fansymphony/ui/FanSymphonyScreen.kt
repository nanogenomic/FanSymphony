package com.nanogenomic.fansymphony.ui

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Tab
import androidx.compose.material3.TabRow
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.ExperimentalMaterial3Api

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.compose.ui.platform.LocalContext
import com.nanogenomic.fansymphony.audio.AndroidMicCapture
import com.nanogenomic.fansymphony.dsp.AcousticEngine
import com.nanogenomic.fansymphony.dsp.AcousticSnapshot
import com.nanogenomic.fansymphony.dsp.HarmonicTarget
import com.nanogenomic.fansymphony.net.HubClient
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private val DarkScheme = darkColorScheme(
    primary = Color(0xFF7ADCF0),
    secondary = Color(0xFFB8C4CE),
    background = Color(0xFF0B0F12),
    surface = Color(0xFF12181D),
    onBackground = Color(0xFFE6EDF3),
    onSurface = Color(0xFFE6EDF3)
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FanSymphonyScreen() {
    var tab by remember { mutableStateOf(0) }
    val tabs = listOf("Meter", "Devices", "Harmonic")

    MaterialTheme(colorScheme = DarkScheme) {
        Scaffold { padding ->
            Column(Modifier.fillMaxSize().padding(padding).background(MaterialTheme.colorScheme.background)) {
                TabRow(selectedTabIndex = tab) {
                    tabs.forEachIndexed { i, title ->
                        Tab(selected = tab == i, onClick = { tab = i }, text = { Text(title) })
                    }
                }
                when (tab) {
                    0 -> MeterTab()
                    1 -> DevicesTab()
                    else -> HarmonicTab()
                }
            }
        }
    }
}

// ---------------------------------------------------------------------
// Tab 1 — live Meter: FFT spectrum + 5-band Warble Radar
// ---------------------------------------------------------------------

@Composable
private fun MeterTab() {
    val context = LocalContext.current
    var hasPermission by remember {
        mutableStateOf(
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.RECORD_AUDIO
            ) == PackageManager.PERMISSION_GRANTED
        )
    }
    val permissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted -> hasPermission = granted }

    val capture = remember { AndroidMicCapture() }
    var capturing by remember { mutableStateOf(false) }
    var snapshot by remember { mutableStateOf<AcousticSnapshot?>(null) }
    val scope = rememberCoroutineScope()

    DisposableEffect(Unit) {
        onDispose { capture.stop() }
    }

    LaunchedEffect(capturing) {
        if (!capturing) return@LaunchedEffect
        while (capturing) {
            delay(1000)
            val samples = capture.latestSamples(2.5f)
            val snap = withContext(Dispatchers.Default) {
                AcousticEngine.analyze(samples, 48000)
            }
            snapshot = snap
        }
    }

    Column(Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (!hasPermission) {
            Button(onClick = { permissionLauncher.launch(Manifest.permission.RECORD_AUDIO) }) {
                Text("Grant microphone access")
            }
            Text(
                "FanSymphony measures fan acoustics through the microphone to detect warbling beats.",
                style = MaterialTheme.typography.bodySmall
            )
            return@Column
        }

        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            Button(onClick = {
                if (capturing) {
                    capture.stop()
                    capturing = false
                } else if (capture.start()) {
                    capturing = true
                }
            }) {
                Text(if (capturing) "Stop listening" else "Start listening")
            }
            snapshot?.let {
                Text(
                    String.format("%.1f dBA", it.splDba),
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold
                )
            }
        }

        snapshot?.let { snap ->
            MetricRow("Dissonance", String.format("%.1f", snap.dissonanceScore))
            MetricRow("Interval", snap.intervalLabel)
            MetricRow(
                "Dominant beat",
                String.format("%.2f Hz (%.0f%% depth)", snap.dominantBeatHz, snap.dominantBeatDepthPct)
            )
            MetricRow("Swing", String.format("%.1f dB", snap.beatSwingDb))

            HorizontalDivider()
            SpectrumCanvas(snap)

            HorizontalDivider()
            Text("5-Band Warble Radar", style = MaterialTheme.typography.titleMedium)
            snap.warbleBands.forEach { wb ->
                WarbleBandRow(wb.label, wb.warbleHz, wb.modDepthPct, wb.swingDb, wb.carrierHz)
            }

            HorizontalDivider()
            snap.topPeaks.take(5).forEach { pk ->
                Text(
                    String.format(
                        "%.1f Hz • %s • %s",
                        pk.freqHz, AcousticEngine.musicalNote(pk.freqHz), pk.sourceHint
                    ),
                    fontFamily = FontFamily.Monospace,
                    fontSize = 12.sp
                )
            }
        } ?: Text("Press Start listening to analyze the room.", style = MaterialTheme.typography.bodyMedium)
    }
}

@Composable
private fun MetricRow(label: String, value: String) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        Text(label, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.secondary)
        Text(value, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
private fun WarbleBandRow(label: String, warbleHz: Double, modPct: Double, swingDb: Double, carrierHz: Double) {
    val active = warbleHz in 0.3..12.0 && modPct >= 12.0
    Column(Modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(
                label + if (active) "  ⚠" else "",
                fontSize = 12.sp,
                color = if (active) Color(0xFFFFB454) else MaterialTheme.colorScheme.secondary
            )
            Text(
                String.format("%.2f Hz • %.0f%% • %.0f dB @ %.0f Hz", warbleHz, modPct, swingDb, carrierHz),
                fontSize = 12.sp,
                fontFamily = FontFamily.Monospace
            )
        }
        LinearProgressIndicator(
            progress = { (modPct / 100.0).toFloat().coerceIn(0f, 1f) },
            modifier = Modifier.fillMaxWidth().height(4.dp),
            color = if (active) Color(0xFFFFB454) else MaterialTheme.colorScheme.primary
        )
    }
}

@Composable
private fun SpectrumCanvas(snapshot: AcousticSnapshot) {
    val hz = snapshot.spectrumBinsHz
    val dba = snapshot.spectrumBinsDba
    val primaryColor = MaterialTheme.colorScheme.primary
    val surfaceColor = MaterialTheme.colorScheme.surface
    Canvas(
        Modifier
            .fillMaxWidth()
            .height(140.dp)
            .background(surfaceColor)
    ) {
        if (hz.size < 2 || dba.size != hz.size) return@Canvas
        val lo = -110.0
        val hi = -10.0
        val path = Path()
        val w = size.width
        val h = size.height
        for (i in hz.indices) {
            val x = (i.toDouble() / (hz.size - 1)) * w.toDouble()
            val t = (((dba[i] - lo) / (hi - lo))).coerceIn(0.0, 1.0)
            val y = h.toDouble() * (1.0 - t)
            if (i == 0) path.moveTo(x.toFloat(), y.toFloat()) else path.lineTo(x.toFloat(), y.toFloat())
        }
        drawPath(path, primaryColor, style = Stroke(width = 2.dp.toPx()))
        // 60/120/180/240 Hz mains ticks
        val fMin = hz.first()
        val fMax = hz.last()
        for (m in listOf(60.0, 120.0, 180.0, 240.0)) {
            if (fMax > fMin && m in fMin..fMax) {
                val x = ((m - fMin) / (fMax - fMin) * w).toFloat()
                drawLine(
                    Color(0xFFFFB454),
                    Offset(x, 0f),
                    Offset(x, h * 0.15f),
                    strokeWidth = 1.5.dp.toPx()
                )
            }
        }
    }
}

// ---------------------------------------------------------------------
// Tab 2 — Devices hub client
// ---------------------------------------------------------------------

@Composable
private fun DevicesTab() {
    val client = remember { HubClient() }
    var url by remember { mutableStateOf(HubClient.DEFAULT_BASE_URL) }
    var status by remember { mutableStateOf("Idle") }
    var deviceRows by remember { mutableStateOf(listOf<String>()) }
    val scope = rememberCoroutineScope()

    Column(Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        OutlinedTextField(
            value = url,
            onValueChange = { url = it },
            singleLine = true,
            label = { Text("FanSymphony hub URL") },
            modifier = Modifier.fillMaxWidth()
        )
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Button(onClick = {
                scope.launch {
                    status = "Checking…"
                    val result = withContext(Dispatchers.IO) {
                        runCatching {
                            client.baseUrl = url
                            client.health().toString(2)
                        }
                    }
                    status = result.getOrNull() ?: "Hub error: ${result.exceptionOrNull()?.message}"
                }
            }) { Text("Hub health") }
            Button(onClick = {
                scope.launch {
                    status = "Discovering…"
                    val result = withContext(Dispatchers.IO) {
                        runCatching {
                            client.baseUrl = url
                            client.discover()
                        }
                    }
                    result.onSuccess {
                        status = "Discovery complete"
                        val arr = it.optJSONArray("devices") ?: it.optJSONArray("fans")
                        deviceRows = (0 until (arr?.length() ?: 0)).map { i -> arr!!.optJSONObject(i)?.toString() ?: "" }
                    }.onFailure {
                        status = "Discovery error: ${it.message}"
                    }
                }
            }) { Text("Discover fans") }
        }
        Text(status, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.secondary)
        LazyColumn(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            items(deviceRows) { row ->
                Card(Modifier.fillMaxWidth()) {
                    Text(row, Modifier.padding(10.dp), fontSize = 12.sp, fontFamily = FontFamily.Monospace)
                }
            }
        }
    }
}

// ---------------------------------------------------------------------
// Tab 3 — Harmonic solver
// ---------------------------------------------------------------------

@Composable
private fun HarmonicTab() {
    var baseHzText by remember { mutableStateOf("220.0") }
    var targets by remember { mutableStateOf<List<HarmonicTarget>>(emptyList()) }
    var error by remember { mutableStateOf<String?>(null) }

    Column(Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text("Harmonic solver", style = MaterialTheme.typography.titleMedium)
        Text(
            "Enter a reference fan tone (Hz) and FanSymphony proposes consonant retarget ratios " +
                "scored with Plomp-Levelt roughness + beat-rate penalty.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.secondary
        )
        OutlinedTextField(
            value = baseHzText,
            onValueChange = { baseHzText = it },
            singleLine = true,
            label = { Text("Reference tone (Hz)") },
            modifier = Modifier.fillMaxWidth()
        )
        Button(onClick = {
            val hz = baseHzText.toDoubleOrNull()
            error = null
            if (hz == null || hz <= 20.0) {
                error = "Enter a frequency above 20 Hz"
            } else {
                targets = AcousticEngine.suggestHarmonicTargets(hz)
            }
        }) { Text("Solve harmonic targets") }
        error?.let { Text(it, color = Color(0xFFFF6B6B), fontSize = 12.sp) }
        targets.forEachIndexed { rank, t ->
            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(10.dp)) {
                    Text(
                        "#${rank + 1}  ${t.ratioLabel} → ${String.format("%.1f Hz", t.targetHz)} " +
                            "(${AcousticEngine.musicalNote(t.targetHz)})",
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 14.sp
                    )
                    Text(
                        String.format("predicted cost %.3f", t.predictedCost),
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.secondary,
                        fontFamily = FontFamily.Monospace
                    )
                }
            }
        }
    }
}
