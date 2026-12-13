package io.github.ibnkabed.locational

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64

/** The pass checks, with a test key (never the service's). */
class PassCheckTest {
    private val key = Base64.getDecoder().decode("wsA3KWH3RGA5esGTuh3DVm+6b0b3p/G/uwNJIrR9258=")
    private val android = "eyJrIjoicGhvbmUiLCJtIjoiYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYSIsInAiOiJhbmRyb2lkIiwiZWsiOiJ4IiwiaWF0IjoxODAwMDAwMDAwLCJleHAiOjE4MDAyNTkyMDB9.Tgwac6KUR61zwQZYmjqh3TgWCD7VOXY33IKJnxL4zAPfEqdwhvgJIQjTIFmuRyX5_YdcXRwso3rhN43fcQCXCg"
    private val ios = "eyJrIjoicGhvbmUiLCJtIjoiYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYSIsInAiOiJpb3MiLCJlayI6IngiLCJpYXQiOjE4MDAwMDAwMDAsImV4cCI6MTgwMDI1OTIwMH0.qFb3vM_JnQqwbwgUQ4A280W6P6P9VCAz2iQ0MkMtv0ObaspfUjgm_gm1be4YXUtuQNTBQ23pdKRT8fRxPeXFAA"
    private val pcToken = "eyJrIjoibGljZW5zZSIsIm0iOiJhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhIiwiZXhwIjoxODAwMjU5MjAwLCJpYXQiOjE4MDAwMDAwMDB9.ejVSdeg4tOlsaRDOUqVK-NYGXBVo4Kw5K2uOqtGxOwRFcxMaT7fQvgncIdSyG_vclKK-NznoOA4acZ_8TzHiCA"

    @Test fun genuinePassIsRead() {
        val p = PassCheck.read(android, key)
        assertNotNull(p)
        assertEquals("android", p!!.platform)
        assertEquals(1800259200L, p.exp)
        assertTrue(PassCheck.valid(p, "android", 1800259199_000))
        assertFalse(PassCheck.valid(p, "android", 1800259200_000))
        assertFalse(PassCheck.valid(PassCheck.read(ios, key), "android", 1800000000_000))
    }

    @Test fun alteredOrForeignPassesAreRefused() {
        val (body, sig) = android.split(".")
        val longer = Base64.getUrlEncoder().withoutPadding().encodeToString(
            String(Base64.getUrlDecoder().decode(body)).replace("1800259200", "1900259200").toByteArray())
        assertNull(PassCheck.read("$longer.$sig", key))
        assertNull(PassCheck.read(pcToken, key))                 // a PC token is not a phone pass
        assertNull(PassCheck.read("junk", key))
        assertNull(PassCheck.read(android, Base64.getDecoder().decode("TYADvmvsiacvOuUvtzw25aT0g7EA69NV0LE5y4jg4r0=")))
    }

    @Test fun turningTheClockBackDoesNotStretchThePass() {
        // Same boot: the clock set back an hour, but 10 s passed on the uptime clock.
        assertEquals(1_000_010_000L, PassCheck.now(wall = 996_400_000, elapsed = 60_000, lastSeen = 1_000_000_000, lastElapsed = 50_000))
        // After a restart (uptime started again): never below the latest time seen.
        assertEquals(1_000_000_000L, PassCheck.now(wall = 900_000_000, elapsed = 5_000, lastSeen = 1_000_000_000, lastElapsed = 50_000))
        // A clock that is right moves on as usual.
        assertEquals(1_000_500_000L, PassCheck.now(wall = 1_000_500_000, elapsed = 60_000, lastSeen = 1_000_000_000, lastElapsed = 50_000))
    }
}
