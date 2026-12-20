package io.github.ibnkabed.locational

import android.annotation.SuppressLint
import android.content.Context
import android.os.SystemClock
import android.provider.Settings
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext
import org.bouncycastle.crypto.params.Ed25519PublicKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.Base64

/**
 * The subscription pass. Locational (the Locational Phone subscription) changes the location only while it holds a
 * pass from the Locational Phone service — signed (Ed25519) and valid 3 days. The first one comes when the user
 * enters the key in the app ([activate]); the key is bound to this phone (an anonymous hash of its Android id) and
 * travels inside the pass sealed, so the app never keeps it. The app renews the pass online by itself about once a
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
    const val SERVICE = "https://locational-phone.pages.dev"
    const val BUY_PAGE = "https://locational-phone.pages.dev/#pricing"
    private val PUBLIC_KEY: ByteArray = Base64.getDecoder().decode("ixSd0JaiVCXn2eE/gEQ04yypOe8+bm95BoY2iK/mKOw=")
    private const val RENEW_AFTER_S = 20 * 3600L
    /** The service's refusals that mean «no subscription»: the pass is dropped at once. */
    private val DEFINITE = setOf("key_invalid", "key_other_phone", "sub_inactive", "license_needed")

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

    /** This phone's anonymous id for the service: a hash of its Android id (stable across reinstalls of this app). */
    @SuppressLint("HardwareIds")
    fun phoneHash(): String {
        val id = Settings.Secure.getString(app.contentResolver, Settings.Secure.ANDROID_ID) ?: "unknown"
        return MessageDigest.getInstance("SHA-256").digest("lphone-android:$id".toByteArray())
            .joinToString("") { "%02x".format(it) }
    }

    /** Enters the key: the service binds it to this phone and answers with the first pass. Returns "" or the reason. */
    suspend fun activate(key: String): String = withContext(Dispatchers.IO) {
        val clean = key.trim()
        if (clean.isEmpty()) return@withContext "license_needed"
        val body = "{\"phone\":\"${phoneHash()}\",\"platform\":\"android\",\"version\":\"${BuildConfig.VERSION_NAME}\"," +
            "\"key\":\"${clean.replace("\\", "").replace("\"", "")}\"}"
        val reply = post("/api/activate", body) ?: return@withContext "offline"
        val fresh = PassCheck.replyField(reply.second, "pass")
        val reason = if (reply.first in 200..299 && fresh != null && accept(fresh)) "" else
            PassCheck.replyField(reply.second, "reason") ?: "offline"
        withContext(Dispatchers.Main) { check() }
        reason
    }

    private fun post(path: String, body: String): Pair<Int, String>? = try {
        val c = URL("$SERVICE$path").openConnection() as HttpURLConnection
        c.requestMethod = "POST"
        c.connectTimeout = 15000
        c.readTimeout = 20000
        c.doOutput = true
        c.setRequestProperty("Content-Type", "application/json")
        c.outputStream.use { it.write(body.toByteArray()) }
        val code = c.responseCode
        code to ((if (code in 200..299) c.inputStream else c.errorStream)?.use { it.readBytes().decodeToString() } ?: "")
    } catch (_: Exception) { null }

    /** Takes a pass from the service, if it is genuine and not older than the one held. */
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
        post("/api/pass", "{\"pass\":\"$token\"}")?.let { (code, body) ->
            PassCheck.replyField(body, "now")?.toLongOrNull()?.let { server ->
                prefs.edit().putLong("seen", maxOf(prefs.getLong("seen", 0), server * 1000)).apply()
            }
            val fresh = PassCheck.replyField(body, "pass")
            val reason = PassCheck.replyField(body, "reason") ?: ""
            when {
                code in 200..299 && fresh != null -> accept(fresh)
                reason in DEFINITE || code == 401 -> prefs.edit().remove("token").putString("reason", reason.ifEmpty { "key_invalid" }).apply()
                else -> {}
            }
        }   // offline: the pass held stays valid until its end
        withContext(Dispatchers.Main) { check() }
    }

    fun explain(s: PassState): String = explain(s.reason)

    fun explain(reason: String): String = when (reason) {
        "sub_inactive" -> "This subscription has ended, so Locational has stopped. Renew it, then enter the key again."
        "key_invalid" -> "This key is not valid. Check it and try again."
        "key_other_phone" -> "This key is already used on another phone. A key works on one phone only."
        "too_many_tries" -> "Too many wrong keys. Wait an hour, then try again."
        "update_required" -> "This version is no longer supported. Download the latest one from locational-phone.pages.dev."
        "offline" -> "No connection to the service. Check the internet and try again."
        "license_needed" -> "Enter your Locational Phone key."
        else -> "Locational works with a Locational Phone subscription. Enter your key to start."
    }
}
