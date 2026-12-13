package io.github.ibnkabed.locational

import android.app.AppOpsManager
import android.content.Context
import android.content.Intent
import android.location.Location
import android.location.LocationManager
import android.location.provider.ProviderProperties
import android.os.Process
import android.os.SystemClock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.util.Locale

data class Point(val lat: Double, val lon: Double)

sealed interface Phase {
    data object Idle : Phase
    data class Waiting(val until: Long) : Phase
    data object Changing : Phase
    data class Changed(val returnAt: Long?) : Phase
    data object Returning : Phase
}

data class LogLine(val time: Long, val text: String, val isError: Boolean)

data class EngineState(
    val phase: Phase = Phase.Idle,
    val status: String = "Ready",
    val lastError: String = "",
    val simulated: Point? = null,
    val simulatedName: String = "",
    val log: List<LogLine> = emptyList(),
) {
    val isPending get() = phase != Phase.Idle
    val isChanged get() = phase is Phase.Changed
}

/**
 * Changes the phone's location from the phone itself, the Android way: the app is the phone's mock location app
 * (Developer options → Select mock location app) and feeds the GPS, network and fused providers a fixed point,
 * once a second, until the real location is returned by removing those test providers.
 * Same plan as the iPhone version: change after a delay, and return after a duration.
 */
object Engine {
    private val providers = listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER, LocationManager.FUSED_PROVIDER)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val _state = MutableStateFlow(EngineState())
    val state: StateFlow<EngineState> = _state
    private var plan: Job? = null
    private var resend: Job? = null
    private lateinit var app: Context
    var places: PlaceStore? = null

    fun init(context: Context) {
        if (!::app.isInitialized) app = context.applicationContext
    }

    private val lm get() = app.getSystemService(LocationManager::class.java)

    /** Whether this app is the phone's mock location app. */
    fun canMock(): Boolean {
        val ops = app.getSystemService(AppOpsManager::class.java)
        return ops.unsafeCheckOpNoThrow(AppOpsManager.OPSTR_MOCK_LOCATION, Process.myUid(), app.packageName) ==
            AppOpsManager.MODE_ALLOWED
    }

    fun start(c: Point, name: String, delaySeconds: Int, durationSeconds: Int?) {
        plan?.cancel()
        resend?.cancel()
        places?.markUsed(c, name)
        val startAt = System.currentTimeMillis() + delaySeconds.coerceAtLeast(0) * 1000L
        _state.update {
            it.copy(phase = Phase.Waiting(startAt), lastError = "",
                status = if (delaySeconds > 0) "The location changes in $delaySeconds s" else "Changing the location…")
        }
        if (!Pass.check()) { fail(Pass.explain(Pass.state.value)); return }
        note("Plan: $name — in $delaySeconds s" + (durationSeconds?.let { ", then back after $it s" } ?: ", no automatic return"))
        if (!canMock()) { fail(NOT_MOCK_APP); return }
        LocationService.start(app)

        plan = scope.launch {
            if (!canMock()) { fail(NOT_MOCK_APP); return@launch }
            val wait = startAt - System.currentTimeMillis()
            if (wait > 0) delay(wait)

            _state.update { it.copy(phase = Phase.Changing, status = "Changing the location…") }
            try {
                addProviders()
                push(c)
            } catch (e: Exception) {
                removeProviders()
                fail(explain(e)); return@launch
            }
            val returnAt = durationSeconds?.let { System.currentTimeMillis() + it.coerceAtLeast(1) * 1000L }
            _state.update {
                it.copy(phase = Phase.Changed(returnAt), simulated = c, simulatedName = name, status = "Location changed to $name")
            }
            note("Location changed to $name (${format(c)})")
            startResending(c)

            if (returnAt == null) return@launch
            val left = returnAt - System.currentTimeMillis()
            if (left > 0) delay(left)
            performReset("the change time ended")
        }
    }

    /** «Return the real location»: cancels any plan and returns the real location at once. */
    fun returnNow() {
        plan?.cancel()
        plan = scope.launch { performReset("returned by hand") }
    }

    /** The app's task removed or the service stopped: never leave the phone on a changed location. */
    fun resetBeforeExit() {
        plan?.cancel()
        resend?.cancel()
        removeProviders()
    }

    private suspend fun performReset(reason: String) {
        resend?.cancel()
        _state.update { it.copy(phase = Phase.Returning, status = "Returning the real location…") }
        val ok = removeProviders()
        delay(300)
        _state.update {
            it.copy(phase = Phase.Idle, simulated = null, simulatedName = "",
                status = if (ok) "The real location is back" else "The location is back, with a warning")
        }
        note("The real location is back ($reason)")
        LocationService.stop(app)
    }

    private fun startResending(c: Point) {
        resend?.cancel()
        resend = scope.launch {
            var tick = 0
            while (isActive) {
                delay(1000)
                if (!_state.value.isChanged) return@launch
                if (++tick % 60 == 0) {
                    // Once a minute: a pass that ends (or is refused) returns the real location.
                    if (tick % 3600 == 0) scope.launch { Pass.renewIfDue() }
                    if (!Pass.check()) { performReset("the subscription pass ended"); return@launch }
                }
                try { push(c) } catch (e: Exception) { note("Resend: ${e.message}", error = true) }
            }
        }
    }

    private fun addProviders() {
        val props = ProviderProperties.Builder()
            .setAccuracy(ProviderProperties.ACCURACY_FINE)
            .setPowerUsage(ProviderProperties.POWER_USAGE_LOW)
            .build()
        for (p in providers) {
            try { lm.removeTestProvider(p) } catch (_: Exception) {}
            lm.addTestProvider(p, props)
            lm.setTestProviderEnabled(p, true)
        }
    }

    private fun push(c: Point) {
        for (p in providers) {
            val loc = Location(p).apply {
                latitude = c.lat
                longitude = c.lon
                accuracy = 3f
                altitude = 0.0
                time = System.currentTimeMillis()
                elapsedRealtimeNanos = SystemClock.elapsedRealtimeNanos()
            }
            lm.setTestProviderLocation(p, loc)
        }
    }

    /** Removing the test providers gives the real providers back. True when nothing went wrong. */
    private fun removeProviders(): Boolean {
        var ok = true
        for (p in providers) {
            try { lm.removeTestProvider(p) } catch (e: IllegalArgumentException) {
                // not added: nothing to remove
            } catch (e: Exception) { ok = false }
        }
        return ok
    }

    private fun fail(text: String) {
        resend?.cancel()
        _state.update { it.copy(lastError = text, status = "Failed", phase = if (it.simulated == null) Phase.Idle else it.phase) }
        note(text, error = true)
        if (_state.value.simulated == null) LocationService.stop(app)
    }

    private fun note(text: String, error: Boolean = false) {
        _state.update { it.copy(log = (listOf(LogLine(System.currentTimeMillis(), text, error)) + it.log).take(200)) }
    }

    fun format(c: Point): String = String.format(Locale.US, "%.6f, %.6f", c.lat, c.lon)

    const val NOT_MOCK_APP = "Locational is not the mock location app yet.\n" +
        "Settings → Developer options → Select mock location app → Locational."

    private fun explain(e: Exception): String = when (e) {
        is SecurityException -> NOT_MOCK_APP
        else -> e.message ?: e.toString()
    }

    fun developerOptions(): Intent =
        Intent(android.provider.Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
}
