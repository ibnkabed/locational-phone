package io.github.ibnkabed.locational

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext
import org.bouncycastle.crypto.params.Ed25519PublicKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer
import java.net.HttpURLConnection
import java.net.URL
import java.util.Base64

/**
 * The subscription pass. Locational comes with a Locational Pro subscription: it changes the location only while it
 * holds a pass from the Locational Pro service — signed (Ed25519) and valid 3 days. Locational Pro gives the first
 * one when it installs the app (an adb broadcast to [PassReceiver]); the app renews it online by itself about once a
 * day. Once the subscription ends the service refuses, and the app stops within the pass's 3 days.
 * The phone's clock cannot be turned back to stretch a pass: the time used never goes below the latest time seen
 * (the service's time included), and it keeps counting with the phone's uptime clock.
 */
data class PassState(val ok: Boolean, val until: Long = 0, val reason: String = "")

/** Pure checks, with no Android parts (unit-tested on the JVM). */
object PassCheck {
    data class Payload(val platform: String, val iat: Long, val exp: Long)

    private fun b64(text: String): ByteArray = Base64.getUrlDecoder().decode(text.trimEnd('='))
    private fun field(json: String, name: String): String? =
        Regex("\"$name\"\\s*:\\s*(\"([^\"]*)\"|(-?\\d+))").find(json)?.let { it.groupValues[2].ifEmpty { it.groupValues[3] } }

    /** The pass's payload when the service signed it and it is a phone pass; null otherwise. */
    fun read(token: String, publicKey: ByteArray): Payload? = try {
        val parts = token.trim().split(".")
        if (parts.size != 2) null else {
            val signer = Ed25519Signer().apply { init(false, Ed25519PublicKeyParameters(publicKey, 0)) }
            val body = parts[0].toByteArray(Charsets.US_ASCII)
            signer.update(body, 0, body.size)
            if (!signer.verifySignature(b64(parts[1]))) null else {
                val json = String(b64(parts[0]), Charsets.UTF_8)
                if (field(json, "k") != "phone") null
                else Payload(field(json, "p") ?: "", field(json, "iat")?.toLong() ?: 0, field(json, "exp")?.toLong() ?: 0)
            }
        }
    } catch (_: Exception) { null }

    /** The time to judge by (ms): never below the latest time seen, counted on with the uptime clock in the same boot. */
    fun now(wall: Long, elapsed: Long, lastSeen: Long, lastElapsed: Long): Long =
        maxOf(wall, if (elapsed >= lastElapsed) lastSeen + (elapsed - lastElapsed) else lastSeen)

    fun valid(p: Payload?, platform: String, nowMs: Long): Boolean = p != null && p.platform == platform && nowMs / 1000 < p.exp

    fun replyField(json: String, name: String) = field(json, name)
}

object Pass {
    const val SERVICE = "https://locational-pro.pages.dev"
    private val PUBLIC_KEY: ByteArray = Base64.getDecoder().decode("TYADvmvsiacvOuUvtzw25aT0g7EA69NV0LE5y4jg4r0=")
    private const val RENEW_AFTER_S = 20 * 3600L
    /** The service's refusals that mean «no subscription»: the pass is dropped at once. */
    private val DEFINITE = setOf("key_invalid", "key_other_machine", "sub_inactive", "region", "license_needed")

    private lateinit var app: Context
    private val _state = MutableStateFlow(PassState(ok = !BuildConfig.REQUIRE_PASS))
    val state: StateFlow<PassState> = _state
    private val prefs get() = app.getSharedPreferences("pass", Context.MODE_PRIVATE)

    fun init(context: Context) {
        if (!::app.isInitialized) app = context.applicationContext
        check()
    }

    private fun now(): Long {
        val p = prefs
        val wall = System.currentTimeMillis()
        val elapsed = SystemClock.elapsedRealtime()
        val t = PassCheck.now(wall, elapsed, p.getLong("seen", 0), p.getLong("seenElapsed", Long.MAX_VALUE))
        p.edit().putLong("seen", t).putLong("seenElapsed", elapsed).apply()
        return t
    }

    /** Whether the app may change the location now. Debug builds (the emulator tests) need no pass. */
    fun check(): Boolean {
        if (!BuildConfig.REQUIRE_PASS) return true
        val payload = prefs.getString("token", null)?.let { PassCheck.read(it, PUBLIC_KEY) }
        val ok = PassCheck.valid(payload, "android", now())
        _state.value = PassState(ok, (payload?.exp ?: 0) * 1000, if (ok) "" else prefs.getString("reason", "") ?: "")
        return ok
    }

    /** Takes a pass given by Locational Pro (or the service), if it is genuine and not older than the one held. */
    fun accept(token: String): Boolean {
        val payload = PassCheck.read(token, PUBLIC_KEY) ?: return false
        if (payload.platform != "android") return false
        val held = prefs.getString("token", null)?.let { PassCheck.read(it, PUBLIC_KEY) }
        if (held != null && held.iat > payload.iat) return false
        prefs.edit().putString("token", token).remove("reason")
            .putLong("seen", maxOf(prefs.getLong("seen", 0), payload.iat * 1000)).apply()
        check()
        return true
    }

    /** Renews the pass online when it is a day old or no longer valid. Never throws. */
    suspend fun renewIfDue() {
        if (!BuildConfig.REQUIRE_PASS) return
        val token = prefs.getString("token", null) ?: return
        val payload = PassCheck.read(token, PUBLIC_KEY)
        if (payload != null && check() && now() / 1000 - payload.iat < RENEW_AFTER_S) return
        renew(token)
    }

    private suspend fun renew(token: String) = withContext(Dispatchers.IO) {
        try {
            val c = URL("$SERVICE/api/phone-pass").openConnection() as HttpURLConnection
            c.requestMethod = "POST"
            c.connectTimeout = 15000
            c.readTimeout = 20000
            c.doOutput = true
            c.setRequestProperty("Content-Type", "application/json")
            c.outputStream.use { it.write("{\"pass\":\"$token\"}".toByteArray()) }
            val code = c.responseCode
            val body = (if (code in 200..299) c.inputStream else c.errorStream)?.use { it.readBytes().decodeToString() } ?: ""
            PassCheck.replyField(body, "now")?.toLongOrNull()?.let { server ->
                prefs.edit().putLong("seen", maxOf(prefs.getLong("seen", 0), server * 1000)).apply()
            }
            val fresh = PassCheck.replyField(body, "pass")
            val reason = PassCheck.replyField(body, "reason") ?: ""
            when {
                code in 200..299 && fresh != null -> accept(fresh)
                reason in DEFINITE || code == 401 -> prefs.edit().remove("token").putString("reason", reason.ifEmpty { "key_invalid" }).apply()
            }
        } catch (_: Exception) {
            // offline: the pass held stays valid until its end
        }
        withContext(Dispatchers.Main) { check() }
    }

    fun explain(s: PassState): String = when (s.reason) {
        "sub_inactive" -> "Your Locational Pro subscription has ended, so Locational has stopped. Renew it, then install the app again from Locational Pro."
        "key_invalid", "key_other_machine", "license_needed" -> "This Locational Pro license is not valid. Install the app from Locational Pro with an active subscription."
        "region" -> "Locational is not available in your region."
        else -> "Locational works with a Locational Pro subscription. Connect the phone to the internet to renew its pass, or install it from Locational Pro on your PC."
    }
}

/** Locational Pro's adb broadcast with a fresh pass; the pass is taken only if its signature is right. */
class PassReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        Pass.init(context)
        intent.getStringExtra("pass")?.let { Pass.accept(it) }
    }
}
