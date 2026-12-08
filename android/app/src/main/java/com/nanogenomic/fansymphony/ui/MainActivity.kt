package com.nanogenomic.fansymphony.ui

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import com.nanogenomic.fansymphony.dsp.AcousticEngine

/**
 * FanSymphony v1.1.0 entry point. The DSP engine is validated by JVM unit
 * tests (AcousticEngineTest) that mirror the Swift/Python references.
 */
class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            MaterialTheme {
                Surface {
                    FanSymphonyScreen()
                }
            }
        }
        // Touch the engine once at startup to warm the JIT and prove wiring.
        AcousticEngine.musicalNote(440.0)
    }
}