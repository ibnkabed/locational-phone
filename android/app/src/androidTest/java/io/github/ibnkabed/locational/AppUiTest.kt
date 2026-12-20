package io.github.ibnkabed.locational

import android.Manifest
import android.graphics.Bitmap
import android.location.LocationManager
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.rule.GrantPermissionRule
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Walks the app in the emulator and really changes the location: search by coordinates, the settings and places
 * sheets, a change refused while Locational is not the mock location app, then (allowed) a change with its timed
 * return, checked in what the phone's GPS reports, and a manual return. A screenshot of each step is kept.
 */
@RunWith(AndroidJUnit4::class)
class AppUiTest {
    @get:Rule(order = 0) val perms: GrantPermissionRule = GrantPermissionRule.grant(
        Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.POST_NOTIFICATIONS)
    @get:Rule(order = 1) val rule = createAndroidComposeRule<MainActivity>()

    private val inst get() = InstrumentationRegistry.getInstrumentation()
    private val pkg get() = inst.targetContext.packageName

    private fun shell(cmd: String) = inst.uiAutomation.executeShellCommand(cmd).close()

    // An emulator service's "isn't responding" box can cover the app (not the app's fault): press its "Wait".
    private fun pressWaitOnSystemBox() = runCatching {
        val ua = inst.uiAutomation
        ua.serviceInfo = ua.serviceInfo.apply {
            flags = flags or android.accessibilityservice.AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
        }
        repeat(3) {
            val waits = ua.windows.mapNotNull { it.root }
                .filter { it.findAccessibilityNodeInfosByText("isn't responding").isNotEmpty() }
                .flatMap { it.findAccessibilityNodeInfosByText("Wait") }
            if (waits.isEmpty()) return@runCatching
            waits.forEach { n ->
                var c: android.view.accessibility.AccessibilityNodeInfo? = n
                while (c != null && !c.isClickable) c = c.parent
                c?.performAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_CLICK)
            }
            Thread.sleep(1000)
        }
    }

    private fun shot(name: String) {
        rule.waitForIdle()
        pressWaitOnSystemBox()
        Thread.sleep(800)
        val bmp = inst.uiAutomation.takeScreenshot() ?: return
        val dir = File(inst.targetContext.getExternalFilesDir(null), "uitest").apply { mkdirs() }
        File(dir, "$name.png").outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun waitFor(text: String, timeout: Long = 15_000) = rule.waitUntil(timeout) {
        rule.onAllNodes(hasText(text, substring = true)).fetchSemanticsNodes().isNotEmpty()
    }

    private fun tap(text: String) {
        rule.waitUntil(10_000) { rule.onAllNodes(hasText(text) and hasClickAction()).fetchSemanticsNodes().isNotEmpty() }
        rule.onAllNodes(hasText(text) and hasClickAction()).onFirst().performClick()
        rule.waitForIdle()
    }

    /** The panel scrolls: bring the control into view, then press it. */
    private fun press(tag: String) {
        rule.waitForIdle()
        Thread.sleep(500)
        rule.onNodeWithTag(tag).performScrollTo().performClick()
        rule.waitForIdle()
    }

    private fun gps() = inst.targetContext.getSystemService(LocationManager::class.java)
        .getLastKnownLocation(LocationManager.GPS_PROVIDER)

    @Test
    fun walkThrough() {
        shell("appops set $pkg android:mock_location deny")
        waitFor("Ready")
        Thread.sleep(5000) // map tiles
        shot("01-start")

        rule.onNodeWithTag("search").performTextInput("48.858370, 2.294481")
        rule.onNodeWithTag("search").performImeAction()
        rule.waitUntil(10_000) { rule.onAllNodes(hasTestTag("coordinates")).fetchSemanticsNodes().isNotEmpty() }
        waitFor("48.858370")
        Thread.sleep(5000) // map tiles and the place name
        shot("02-place-chosen")

        rule.onNodeWithTag("settings").performClick()
        waitFor("How it works")
        waitFor("Not selected")
        shot("03-settings")
        tap("Done")

        press("places")
        waitFor("Recent places")
        shot("04-places")
        tap("Done")

        // Not the mock location app yet: the change is refused with what to do.
        press("start")
        waitFor("Failed")
        waitFor("Select mock location app")
        shot("05-not-mock-app")

        // Chosen as the mock location app: the change happens after 5 s and returns 5 s later.
        shell("appops set $pkg android:mock_location allow")
        press("start")
        Thread.sleep(1000)
        shot("06-waiting")
        waitFor("Location changed", 20_000)
        Thread.sleep(1500)
        val changed = gps()
        assertTrue("GPS: $changed", changed != null && kotlin.math.abs(changed.latitude - 48.858370) < 1e-4 &&
            kotlin.math.abs(changed.longitude - 2.294481) < 1e-4 && changed.isMock)
        waitFor("(changed)")
        shot("07-changed")
        waitFor("The real location is back", 20_000)
        Thread.sleep(2500)
        shot("08-returned-on-time")
        val back = gps()
        assertTrue("GPS after return: $back", back == null || !back.isMock)

        // Manual return while changed.
        press("start")
        waitFor("Location changed", 20_000)
        press("return")
        waitFor("The real location is back", 10_000)
        shot("09-returned-by-hand")

        press("places")
        waitFor("48.858370")
        shot("10-places-used")
        tap("Done")
        assertEquals(Phase.Idle, Engine.state.value.phase)
    }
}
