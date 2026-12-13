package io.github.ibnkabed.locational

import android.content.Context
import android.location.Location
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLDecoder
import java.net.URLEncoder
import java.util.UUID

data class Place(
    val id: String = UUID.randomUUID().toString(),
    val name: String,
    val lat: Double,
    val lon: Double,
    val favorite: Boolean = false,
    val pinned: Boolean = false,
    val used: Long = 0,
) {
    val point get() = Point(lat, lon)

    fun distanceTo(c: Point): Float {
        val r = FloatArray(1)
        Location.distanceBetween(lat, lon, c.lat, c.lon, r)
        return r[0]
    }
}

/** Saved places: the favorites (one pinned) and every place used. A place within 50 m of a saved one is the same place. */
class PlaceStore(context: Context) {
    private val prefs = context.getSharedPreferences("places", Context.MODE_PRIVATE)
    private val _places = MutableStateFlow(load())
    val places: StateFlow<List<Place>> = _places

    val pinned get() = _places.value.firstOrNull { it.pinned }
    fun favorites(all: List<Place>) = all.filter { it.favorite }.sortedWith(compareBy({ if (it.pinned) 0 else 1 }, { it.name }))
    fun recents(all: List<Place>) = all.filter { !it.favorite }.sortedByDescending { it.used }.take(12)
    fun same(c: Point) = _places.value.firstOrNull { it.distanceTo(c) <= 50 }

    fun markUsed(c: Point, name: String) = edit { list ->
        val i = list.indexOfFirst { it.distanceTo(c) <= 50 }
        if (i >= 0) {
            val p = list[i]
            list[i] = p.copy(used = System.currentTimeMillis(),
                name = if (p.name.isEmpty() || p.name.startsWith("Point ")) name else p.name)
        } else list += Place(name = name, lat = c.lat, lon = c.lon, used = System.currentTimeMillis())
    }

    fun toggleFavorite(c: Point, name: String) = edit { list ->
        val i = list.indexOfFirst { it.distanceTo(c) <= 50 }
        if (i >= 0) {
            val fav = !list[i].favorite
            list[i] = list[i].copy(favorite = fav, pinned = list[i].pinned && fav)
        } else list += Place(name = name, lat = c.lat, lon = c.lon, favorite = true)
    }

    fun pin(place: Place) = edit { list ->
        for (i in list.indices) list[i] = list[i].copy(pinned = list[i].id == place.id,
            favorite = list[i].favorite || list[i].id == place.id)
    }

    fun rename(place: Place, name: String) = edit { list ->
        val i = list.indexOfFirst { it.id == place.id }
        if (i >= 0) list[i] = list[i].copy(name = name)
    }

    fun delete(place: Place) = edit { list -> list.removeAll { it.id == place.id } }

    private fun edit(change: (MutableList<Place>) -> Unit) {
        val list = _places.value.toMutableList()
        change(list)
        _places.value = list
        val arr = JSONArray()
        for (p in list) arr.put(JSONObject().apply {
            put("id", p.id); put("name", p.name); put("lat", p.lat); put("lon", p.lon)
            put("favorite", p.favorite); put("pinned", p.pinned); put("used", p.used)
        })
        prefs.edit().putString("places.v1", arr.toString()).apply()
    }

    private fun load(): List<Place> {
        val text = prefs.getString("places.v1", null) ?: return emptyList()
        return try {
            val arr = JSONArray(text)
            (0 until arr.length()).map { arr.getJSONObject(it) }.map {
                Place(it.getString("id"), it.getString("name"), it.getDouble("lat"), it.getDouble("lon"),
                    it.optBoolean("favorite"), it.optBoolean("pinned"), it.optLong("used"))
            }
        } catch (_: Exception) { emptyList() }
    }
}

/** Google Maps and Apple Maps links: coordinates in a link are used as they are; a short link is followed and read. */
object MapLinks {
    private const val NUM = """(-?\d{1,3}\.\d+)"""
    private val patterns = listOf(
        "!3d$NUM!4d$NUM",
        "@$NUM,$NUM",
        """[?&](?:q|ll|sll|query|center|destination|daddr|coordinate)=$NUM(?:,|%2C)\+?$NUM""",
        "center=$NUM%2C$NUM",
    ).map { Regex(it, RegexOption.IGNORE_CASE) }

    private val hosts = setOf("maps.app.goo.gl", "goo.gl", "maps.google.com", "www.google.com", "google.com",
        "maps.apple.com", "maps.apple", "www.google.com.sa", "google.com.sa")

    fun isLink(text: String): Boolean = try {
        val u = URI(text.trim())
        (u.scheme?.lowercase() == "http" || u.scheme?.lowercase() == "https") && u.host?.lowercase() in hosts
    } catch (_: Exception) { false }

    /** The first link in a shared text («Place name https://maps.app.goo.gl/…»). */
    fun firstLink(text: String): String? = Regex("""https?://\S+""").find(text)?.value

    fun coordinates(text: String): Point? {
        for (p in patterns) {
            val m = p.find(text) ?: continue
            val lat = m.groupValues[1].toDoubleOrNull() ?: continue
            val lon = m.groupValues[2].toDoubleOrNull() ?: continue
            if (lat in -90.0..90.0 && lon in -180.0..180.0 && !(lat == 0.0 && lon == 0.0)) return Point(lat, lon)
        }
        return null
    }

    fun name(url: String): String {
        val u = try { URI(url) } catch (_: Exception) { return "" }
        val q = u.rawQuery?.split("&")?.map { it.split("=", limit = 2) }
            ?.firstOrNull { it[0] == "q" || it[0] == "name" }?.getOrNull(1)
            ?.let { URLDecoder.decode(it, "UTF-8") }
        if (q != null && coordinates("?q=" + q.replace(" ", "")) == null) return q.split(",").first().trim()
        val parts = (u.rawPath ?: "").split("/")
        val i = parts.indexOf("place")
        if (i >= 0 && i + 1 < parts.size) return URLDecoder.decode(parts[i + 1], "UTF-8").split(",").first().trim()
        return ""
    }

    suspend fun resolve(link: String): Pair<Point, String> = withContext(Dispatchers.IO) {
        val text = link.trim()
        if (!isLink(text)) throw IllegalArgumentException("Not a map link")
        coordinates(text)?.let { return@withContext it to name(text) }
        val conn = URL(text).openConnection() as HttpURLConnection
        conn.instanceFollowRedirects = true
        conn.connectTimeout = 12_000; conn.readTimeout = 12_000
        conn.setRequestProperty("User-Agent",
            "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130 Mobile Safari/537.36")
        conn.setRequestProperty("Accept-Language", "en")
        val page = conn.inputStream.use { s ->
            val buf = java.io.ByteArrayOutputStream()
            val chunk = ByteArray(16_384)
            while (buf.size() < 600_000) { val n = s.read(chunk); if (n < 0) break; buf.write(chunk, 0, n) }
            buf.toString("UTF-8")
        }
        val final = conn.url.toString()
        val c = coordinates(final) ?: coordinates(page) ?: throw IllegalStateException("No coordinates found in the link")
        c to name(final)
    }
}

data class Found(val name: String, val detail: String, val point: Point)

/** Place search and place names from OpenStreetMap (Nominatim): no key and no Google services. */
object Search {
    private const val UA = "Locational/1.0 (Android; io.github.ibnkabed.locational)"

    private fun get(url: String): String {
        val conn = URL(url).openConnection() as HttpURLConnection
        conn.connectTimeout = 12_000; conn.readTimeout = 12_000
        conn.setRequestProperty("User-Agent", UA)
        conn.setRequestProperty("Accept-Language", "en")
        return conn.inputStream.use { String(it.readBytes()) }
    }

    suspend fun find(text: String, near: Point?): List<Found> = withContext(Dispatchers.IO) {
        val q = URLEncoder.encode(text, "UTF-8")
        val box = near?.let { "&viewbox=${it.lon - 3},${it.lat + 3},${it.lon + 3},${it.lat - 3}" } ?: ""
        val arr = JSONArray(get("https://nominatim.openstreetmap.org/search?format=jsonv2&limit=10&q=$q$box"))
        (0 until arr.length()).map { arr.getJSONObject(it) }.map {
            val display = it.optString("display_name")
            Found(it.optString("name").ifEmpty { display.substringBefore(",") }, display,
                Point(it.getString("lat").toDouble(), it.getString("lon").toDouble()))
        }
    }

    suspend fun nameOf(c: Point): String? = withContext(Dispatchers.IO) {
        try {
            val o = JSONObject(get("https://nominatim.openstreetmap.org/reverse?format=jsonv2&zoom=18&lat=${c.lat}&lon=${c.lon}"))
            o.optString("name").ifEmpty { o.optString("display_name").substringBefore(",") }.ifEmpty { null }
        } catch (_: Exception) { null }
    }
}
