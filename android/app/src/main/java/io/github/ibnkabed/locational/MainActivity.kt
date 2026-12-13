package io.github.ibnkabed.locational

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.mutableStateOf
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.launch
import org.osmdroid.config.Configuration

class MainActivity : ComponentActivity() {
    /** A map link shared into the app («Share» in Google Maps or a browser). */
    val shared = mutableStateOf<String?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Configuration.getInstance().apply {
            userAgentValue = packageName
            osmdroidBasePath = cacheDir
            osmdroidTileCache = cacheDir.resolve("tiles")
        }
        Engine.init(this)
        Pass.init(this)
        val store = App.places(this)
        Engine.places = store
        take(intent)
        enableEdgeToEdge()
        setContent { LocationalScreen(store, shared) }
    }

    override fun onResume() {
        super.onResume()
        lifecycleScope.launch { Pass.renewIfDue() }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        take(intent)
    }

    private fun take(intent: Intent?) {
        if (intent?.action == Intent.ACTION_SEND) shared.value = intent.getStringExtra(Intent.EXTRA_TEXT)
    }
}

object App {
    private var store: PlaceStore? = null
    fun places(context: Context): PlaceStore = store ?: PlaceStore(context.applicationContext).also { store = it }
}

/** What the phone reads now, and whether it is changed (Location.isMock). */
class Watcher(private val context: Context, private val onFix: (Location) -> Unit) : LocationListener {
    private val lm = context.getSystemService(LocationManager::class.java)

    @SuppressLint("MissingPermission")
    fun start() {
        if (context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) return
        for (p in listOf(LocationManager.GPS_PROVIDER, LocationManager.FUSED_PROVIDER)) {
            try {
                lm.getLastKnownLocation(p)?.let(onFix)
                lm.requestLocationUpdates(p, 1000L, 0f, this, context.mainLooper)
            } catch (_: Exception) {}
        }
    }

    fun stop() = lm.removeUpdates(this)

    override fun onLocationChanged(location: Location) = onFix(location)
    override fun onProviderEnabled(provider: String) {}
    override fun onProviderDisabled(provider: String) {}
}
