package io.github.ibnkabed.locational

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AddCircle
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.LocationOn
import androidx.compose.material.icons.filled.MyLocation
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.RemoveCircle
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.StarBorder
import androidx.compose.material.icons.outlined.PushPin
import androidx.compose.material.icons.outlined.Stars
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.lightColorScheme
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.osmdroid.events.MapEventsReceiver
import org.osmdroid.tileprovider.tilesource.TileSourceFactory
import org.osmdroid.util.GeoPoint
import org.osmdroid.views.CustomZoomButtonsController
import org.osmdroid.views.MapView
import org.osmdroid.views.overlay.MapEventsOverlay
import org.osmdroid.views.overlay.Marker
import java.text.DateFormat
import java.util.Date
import kotlin.math.ceil

val brandBlue = Color(0xFF0A84FF)
private val grouped = Color(0xFFF2F2F7)
private val card = Color.White
private val secondary = Color(0xFF6E6E73)

private data class Move(val point: Point, val seq: Int)

@Composable
fun LocationalScreen(store: PlaceStore, shared: MutableState<String?>) {
    MaterialTheme(colorScheme = lightColorScheme(primary = brandBlue)) {
        CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
            val pass by Pass.state.collectAsState()
            if (pass.ok) Main(store, shared) else Locked(pass)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Main(store: PlaceStore, shared: MutableState<String?>) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val engine by Engine.state.collectAsState()
    val places by store.places.collectAsState()
    val prefs = remember { ctx.getSharedPreferences("settings", Context.MODE_PRIVATE) }
    val focus = LocalFocusManager.current

    var selected by remember { mutableStateOf<Point?>(null) }
    var selectedName by remember { mutableStateOf("") }
    var move by remember { mutableStateOf<Move?>(null) }
    var seq by remember { mutableIntStateOf(0) }
    var query by remember { mutableStateOf("") }
    var searching by remember { mutableStateOf(false) }
    var results by remember { mutableStateOf<List<Found>>(emptyList()) }
    var showResults by remember { mutableStateOf(false) }
    var searchError by remember { mutableStateOf("") }
    var showPlaces by remember { mutableStateOf(false) }
    var showSettings by remember { mutableStateOf(false) }
    var delaySeconds by remember { mutableIntStateOf(prefs.getInt("delaySeconds", 5)) }
    var durationSeconds by remember { mutableIntStateOf(prefs.getInt("durationSeconds", 5)) }
    var autoReturn by remember { mutableStateOf(prefs.getBoolean("autoReturn", true)) }
    var here by remember { mutableStateOf<android.location.Location?>(null) }
    var permTick by remember { mutableIntStateOf(0) }
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }

    fun choose(c: Point, name: String, moveMap: Boolean) {
        selected = c
        val saved = store.same(c)
        selectedName = if (saved != null && (name.isEmpty() || saved.favorite)) saved.name else name
        if (moveMap) { seq += 1; move = Move(c, seq) }
        if (selectedName.isEmpty()) scope.launch {
            val n = Search.nameOf(c)
            if (selected == c) selectedName = n ?: "Point ${Engine.format(c)}"
        }
    }

    suspend fun open(text: String) {
        val t = text.trim()
        if (t.isEmpty()) return
        searchError = ""
        searching = true
        try {
            val link = MapLinks.firstLink(t)?.takeIf { MapLinks.isLink(it) }
            if (link != null) {
                val (c, name) = MapLinks.resolve(link)
                choose(c, name, true); query = ""; return
            }
            MapLinks.coordinates("@" + t.replace(" ", ""))?.let { choose(it, "", true); query = ""; return }
            val found = Search.find(t, here?.let { Point(it.latitude, it.longitude) })
            results = found
            when {
                found.size == 1 -> choose(found[0].point, found[0].name, true)
                found.isEmpty() -> searchError = "No results"
                else -> showResults = true
            }
        } catch (e: Exception) {
            searchError = e.message ?: "No results"
        } finally {
            searching = false
        }
    }

    val permissions = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { permTick += 1 }
    LaunchedEffect(Unit) {
        if (ctx.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
            permissions.launch(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION,
                Manifest.permission.POST_NOTIFICATIONS))
        }
        store.pinned?.let { if (selected == null) choose(it.point, it.name, true) }
    }
    DisposableEffect(permTick) {
        val w = Watcher(ctx) { here = it }
        w.start()
        onDispose { w.stop() }
    }
    LaunchedEffect(Unit) { while (true) { now = System.currentTimeMillis(); delay(500) } }
    LaunchedEffect(shared.value) {
        shared.value?.let { shared.value = null; open(it) }
    }

    Box(Modifier.fillMaxSize().background(grouped)) {
        Column(Modifier.fillMaxSize()) {
            OsmMap(selected, selectedName, engine.simulated, here, move, Modifier.weight(1f).fillMaxWidth()) {
                choose(it, "", false)
            }
            Column(
                Modifier.fillMaxWidth().heightIn(max = 430.dp).verticalScroll(rememberScrollState())
                    .navigationBarsPadding().padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                StatusCard(engine, now)
                PlaceRow(selected, selectedName, places) { c, n -> store.toggleFavorite(c, n) }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    places.firstOrNull { it.pinned }?.let { pin ->
                        Chip(pin.name, Icons.Filled.PushPin, brandBlue, brandBlue.copy(alpha = 0.12f)) {
                            choose(pin.point, pin.name, true)
                        }
                    }
                    Spacer(Modifier.weight(1f))
                    Chip("Favorites and recent", Icons.Outlined.Stars, Color.Black, card, Modifier.testTag("places")) {
                        showPlaces = true
                    }
                }
                Column(
                    Modifier.fillMaxWidth().background(card, RoundedCornerShape(12.dp)).padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    SecondsField("Change after", delaySeconds, 0..3600, !engine.isPending) {
                        delaySeconds = it; prefs.edit().putInt("delaySeconds", it).apply()
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("Return the real location automatically", Modifier.weight(1f))
                        Switch(autoReturn, { autoReturn = it; prefs.edit().putBoolean("autoReturn", it).apply() },
                            enabled = !engine.isPending,
                            colors = SwitchDefaults.colors(checkedTrackColor = brandBlue))
                    }
                    if (autoReturn) SecondsField("Return the real location after", durationSeconds, 1..86_400, !engine.isPending) {
                        durationSeconds = it; prefs.edit().putInt("durationSeconds", it).apply()
                    }
                }
                Button(
                    onClick = {
                        val c = selected ?: return@Button
                        val name = selectedName.ifEmpty { "Point ${Engine.format(c)}" }
                        Engine.start(c, name, delaySeconds, if (autoReturn) durationSeconds else null)
                    },
                    enabled = selected != null && !engine.isPending,
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = brandBlue),
                    modifier = Modifier.fillMaxWidth().heightIn(min = 50.dp).testTag("start"),
                ) { Text(if (engine.isPending) "In progress…" else "Change the location", fontWeight = FontWeight.SemiBold, fontSize = 17.sp) }
                TextButton(
                    onClick = { Engine.returnNow() },
                    enabled = engine.phase != Phase.Returning,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth().heightIn(min = 50.dp).background(card, RoundedCornerShape(12.dp))
                        .border(1.dp, Color.Red.copy(alpha = 0.35f), RoundedCornerShape(12.dp)).testTag("return"),
                ) { Text("Return the real location", color = Color.Red, fontWeight = FontWeight.SemiBold, fontSize = 17.sp) }
                ReportedRow(here, ctx)
            }
        }

        Column(Modifier.statusBarsPadding().padding(horizontal = 12.dp, vertical = 8.dp)) {
            Surface(shape = RoundedCornerShape(14.dp), color = Color.White.copy(alpha = 0.96f), shadowElevation = 4.dp) {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(start = 12.dp)) {
                    Icon(Icons.Filled.Search, null, tint = secondary)
                    TextField(
                        value = query, onValueChange = { query = it },
                        placeholder = { Text("Search a place, paste a map link or coordinates", maxLines = 1) },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                        keyboardActions = KeyboardActions(onSearch = { focus.clearFocus(); scope.launch { open(query) } }),
                        colors = TextFieldDefaults.colors(
                            focusedContainerColor = Color.Transparent, unfocusedContainerColor = Color.Transparent,
                            focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent),
                        modifier = Modifier.weight(1f).testTag("search"),
                    )
                    if (searching) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    if (query.isNotEmpty()) IconButton({ query = ""; searchError = "" }) {
                        Icon(Icons.Filled.Cancel, "Clear", tint = secondary)
                    }
                    IconButton({ showSettings = true }, Modifier.testTag("settings")) {
                        Icon(Icons.Filled.Settings, "Settings", tint = brandBlue)
                    }
                }
            }
            if (searchError.isNotEmpty()) {
                Text(searchError, color = Color.Red, fontSize = 13.sp,
                    modifier = Modifier.padding(top = 6.dp).background(Color.White, RoundedCornerShape(8.dp)).padding(6.dp))
            }
        }
    }

    if (showResults) Sheet("Search results", { showResults = false }) {
        LazyColumn {
            items(results) { r ->
                Column(Modifier.fillMaxWidth().clickable { choose(r.point, r.name, true); showResults = false }
                    .padding(horizontal = 16.dp, vertical = 10.dp)) {
                    Text(r.name)
                    Text(r.detail, fontSize = 12.sp, color = secondary, maxLines = 2)
                }
                HorizontalDivider()
            }
        }
    }
    if (showPlaces) Sheet("Places", { showPlaces = false }) {
        PlacesList(store, places) { p -> choose(p.point, p.name, true); showPlaces = false }
    }
    if (showSettings) Sheet("Settings", { showSettings = false }) { SettingsPane(engine) }
}

@Composable
private fun OsmMap(
    selected: Point?, selectedName: String, simulated: Point?, here: android.location.Location?, move: Move?,
    modifier: Modifier, onTap: (Point) -> Unit,
) {
    val ctx = LocalContext.current
    val tap by rememberUpdatedState(onTap)
    var centered by remember { mutableStateOf(false) }
    val map = remember {
        MapView(ctx).apply {
            setTileSource(TileSourceFactory.MAPNIK)
            setMultiTouchControls(true)
            zoomController.setVisibility(CustomZoomButtonsController.Visibility.NEVER)
            isTilesScaledToDpi = true
            controller.setZoom(3.0)
            controller.setCenter(GeoPoint(20.0, 20.0))
            overlays.add(MapEventsOverlay(object : MapEventsReceiver {
                override fun singleTapConfirmedHelper(p: GeoPoint): Boolean { tap(Point(p.latitude, p.longitude)); return true }
                override fun longPressHelper(p: GeoPoint) = false
            }))
        }
    }
    DisposableEffect(map) {
        map.onResume()
        onDispose { map.onPause(); map.onDetach() }
    }
    LaunchedEffect(move) { move?.let { map.controller.animateTo(GeoPoint(it.point.lat, it.point.lon), 17.0, 600L) } }
    LaunchedEffect(here != null) {
        if (!centered && move == null && here != null) {
            centered = true
            map.controller.setZoom(15.0)
            map.controller.setCenter(GeoPoint(here.latitude, here.longitude))
        }
    }
    AndroidView({ map }, modifier) { m ->
        m.overlays.removeAll { it is Marker }
        here?.let {
            Marker(m).apply {
                position = GeoPoint(it.latitude, it.longitude)
                icon = ContextCompat.getDrawable(ctx, R.drawable.dot_here)
                setAnchor(Marker.ANCHOR_CENTER, Marker.ANCHOR_CENTER)
                setInfoWindow(null)
                m.overlays.add(this)
            }
        }
        selected?.let {
            Marker(m).apply {
                position = GeoPoint(it.lat, it.lon)
                title = selectedName.ifEmpty { "Chosen place" }
                icon = ContextCompat.getDrawable(ctx, R.drawable.pin_red)
                setAnchor(Marker.ANCHOR_CENTER, Marker.ANCHOR_BOTTOM)
                m.overlays.add(this)
            }
        }
        simulated?.let {
            Marker(m).apply {
                position = GeoPoint(it.lat, it.lon)
                title = "Changed location"
                icon = ContextCompat.getDrawable(ctx, R.drawable.dot_blue)
                setAnchor(Marker.ANCHOR_CENTER, Marker.ANCHOR_CENTER)
                m.overlays.add(this)
            }
        }
        m.invalidate()
    }
}

@Composable
private fun StatusCard(s: EngineState, now: Long) {
    val color = when (s.phase) {
        Phase.Idle -> if (s.lastError.isEmpty()) Color.Gray else Color.Red
        is Phase.Changed -> brandBlue
        else -> Color(0xFFFF9500)
    }
    val line = when (val p = s.phase) {
        Phase.Idle -> s.status
        is Phase.Waiting -> {
            val left = ceil((p.until - now) / 1000.0).toInt().coerceAtLeast(0)
            if (left > 0) "The location changes in $left s" else "Changing the location…"
        }
        Phase.Changing -> "Changing the location…"
        is Phase.Changed -> {
            val name = if (s.simulatedName.isEmpty()) "" else " to ${s.simulatedName}"
            p.returnAt?.let {
                "Location changed$name — back in ${ceil((it - now) / 1000.0).toInt().coerceAtLeast(0)} s"
            } ?: "Location changed$name"
        }
        Phase.Returning -> "Returning the real location…"
    }
    Row(Modifier.fillMaxWidth().background(card, RoundedCornerShape(12.dp)).padding(12.dp)) {
        Box(Modifier.padding(top = 6.dp).size(12.dp).background(color, CircleShape))
        Spacer(Modifier.width(10.dp))
        Column {
            Text(line, fontWeight = FontWeight.SemiBold, fontSize = 17.sp, modifier = Modifier.testTag("status"))
            if (s.lastError.isNotEmpty()) Text(s.lastError, color = Color.Red, fontSize = 13.sp, modifier = Modifier.testTag("error"))
        }
    }
}

@Composable
private fun PlaceRow(selected: Point?, name: String, places: List<Place>, onStar: (Point, String) -> Unit) {
    Row(Modifier.fillMaxWidth().background(card, RoundedCornerShape(12.dp)).padding(12.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.Filled.LocationOn, null, tint = Color.Red, modifier = Modifier.size(28.dp))
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(if (selected == null) "Tap the map or search to choose a place" else name.ifEmpty { "Chosen place" },
                fontWeight = FontWeight.SemiBold)
            selected?.let {
                CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                    Text(Engine.format(it), fontSize = 12.sp, color = secondary, modifier = Modifier.testTag("coordinates"))
                }
            }
        }
        selected?.let { c ->
            val fav = places.firstOrNull { it.distanceTo(c) <= 50 }?.favorite ?: false
            IconButton({ onStar(c, name.ifEmpty { "Point ${Engine.format(c)}" }) }, Modifier.testTag("star")) {
                Icon(if (fav) Icons.Filled.Star else Icons.Filled.StarBorder, "Favorite",
                    tint = if (fav) Color(0xFFFFCC00) else secondary)
            }
        }
    }
}

@Composable
private fun Chip(text: String, icon: androidx.compose.ui.graphics.vector.ImageVector, fg: Color, bg: Color,
                 modifier: Modifier = Modifier, onClick: () -> Unit) {
    Row(modifier.background(bg, RoundedCornerShape(50)).clickable(onClick = onClick).padding(horizontal = 12.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = fg, modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(6.dp))
        Text(text, color = fg, fontSize = 14.sp)
    }
}

/** Seconds with − / + and quick picks. */
@Composable
private fun SecondsField(title: String, value: Int, range: IntRange, enabled: Boolean, onChange: (Int) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(title, Modifier.weight(1f), color = brandBlue)
            IconButton({ onChange((value - 1).coerceAtLeast(range.first)) }, enabled = enabled) {
                Icon(Icons.Filled.RemoveCircle, "Less", tint = brandBlue)
            }
            Text(describe(value), fontWeight = FontWeight.SemiBold, color = brandBlue, fontSize = 18.sp,
                modifier = Modifier.widthIn(min = 70.dp))
            IconButton({ onChange((value + 1).coerceAtMost(range.last)) }, enabled = enabled) {
                Icon(Icons.Filled.AddCircle, "More", tint = brandBlue)
            }
        }
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            for (s in listOf(5, 10, 30, 60, 300).filter { it in range }) {
                val on = value == s
                Text(describe(s), fontSize = 12.sp, color = if (on) brandBlue else Color.Black,
                    modifier = Modifier.background(if (on) brandBlue.copy(alpha = 0.18f) else Color(0x14767680), RoundedCornerShape(50))
                        .clickable(enabled = enabled) { onChange(s) }.padding(horizontal = 10.dp, vertical = 5.dp))
            }
        }
    }
}

fun describe(s: Int): String = when {
    s < 60 -> "$s s"
    s % 60 == 0 -> "${s / 60} min"
    else -> "${s / 60} min ${s % 60} s"
}

@Composable
private fun ReportedRow(here: android.location.Location?, ctx: Context) {
    val mock = here?.isMock == true
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(horizontal = 4.dp)) {
        Icon(Icons.Filled.MyLocation, null, tint = if (mock) brandBlue else Color(0xFF34C759), modifier = Modifier.size(16.dp))
        Spacer(Modifier.width(8.dp))
        val text = when {
            here != null -> "The phone reads now: " + Engine.format(Point(here.latitude, here.longitude)) +
                if (mock) " (changed)" else " (real)"
            ctx.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED ->
                "Location permission not granted: allow it in Settings"
            else -> "Waiting for a location reading…"
        }
        Text(text, fontSize = 12.sp, color = secondary, modifier = Modifier.testTag("reported"))
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Sheet(title: String, onClose: () -> Unit, content: @Composable () -> Unit) {
    ModalBottomSheet(onDismissRequest = onClose, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = grouped) {
        CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
            Column {
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(title, fontWeight = FontWeight.Bold, fontSize = 18.sp, modifier = Modifier.weight(1f))
                    TextButton(onClose) { Text("Done", fontWeight = FontWeight.SemiBold) }
                }
                content()
            }
        }
    }
}

@Composable
private fun PlacesList(store: PlaceStore, places: List<Place>, onPick: (Place) -> Unit) {
    var renaming by remember { mutableStateOf<Place?>(null) }
    var newName by remember { mutableStateOf("") }
    LazyColumn(Modifier.padding(horizontal = 16.dp)) {
        item { Section("Favorites") }
        val favs = store.favorites(places)
        if (favs.isEmpty()) item { Hint("No favorites yet: tap the star beside the chosen place.") }
        items(favs, key = { it.id }) { p -> PlaceItem(p, store, onPick) { newName = p.name; renaming = p } }
        item { Section("Recent places") }
        val recents = store.recents(places)
        if (recents.isEmpty()) item { Hint("Every place you use is saved here.") }
        items(recents, key = { it.id }) { p -> PlaceItem(p, store, onPick) { newName = p.name; renaming = p } }
        item { Spacer(Modifier.navigationBarsPadding().padding(bottom = 16.dp)) }
    }
    renaming?.let { p ->
        AlertDialog(
            onDismissRequest = { renaming = null },
            title = { Text("Place name") },
            text = { OutlinedTextField(newName, { newName = it }, singleLine = true, label = { Text("Name") }) },
            confirmButton = {
                TextButton({
                    if (newName.isNotBlank()) store.rename(p, newName.trim())
                    renaming = null
                }) { Text("Save") }
            },
            dismissButton = { TextButton({ renaming = null }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun Section(text: String) =
    Text(text, fontSize = 13.sp, color = secondary, modifier = Modifier.padding(top = 14.dp, bottom = 6.dp))

@Composable
private fun Hint(text: String) =
    Text(text, color = secondary, modifier = Modifier.fillMaxWidth().background(card, RoundedCornerShape(10.dp)).padding(12.dp))

@Composable
private fun PlaceItem(p: Place, store: PlaceStore, onPick: (Place) -> Unit, onRename: () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(vertical = 2.dp).background(card, RoundedCornerShape(10.dp))
        .clickable { onPick(p) }.padding(start = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(when { p.pinned -> Icons.Filled.PushPin; p.favorite -> Icons.Filled.Star; else -> Icons.Filled.History }, null,
            tint = when { p.pinned -> brandBlue; p.favorite -> Color(0xFFFFCC00); else -> secondary })
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f).padding(vertical = 8.dp)) {
            Text(p.name)
            CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                Text(Engine.format(p.point), fontSize = 12.sp, color = secondary)
            }
        }
        if (p.favorite && !p.pinned) IconButton({ store.pin(p) }) { Icon(Icons.Outlined.PushPin, "Pin", tint = brandBlue) }
        IconButton(onRename) { Icon(Icons.Filled.Edit, "Rename", tint = Color(0xFFFF9500)) }
        IconButton({ store.delete(p) }) { Icon(Icons.Filled.Delete, "Delete", tint = Color.Red) }
    }
}

/**
 * Shown instead of the app while it holds no valid subscription pass: the key field (the key is bound to this phone
 * on the first entry), then the one Android step the app cannot do by itself, choosing it as the mock location app.
 */
@Composable
private fun Locked(pass: PassState) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var key by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var said by remember { mutableStateOf("") }
    Column(Modifier.fillMaxSize().background(grouped).statusBarsPadding().padding(28.dp).testTag("locked"),
        verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        Icon(Icons.Filled.LocationOn, null, tint = brandBlue, modifier = Modifier.size(56.dp))
        Spacer(Modifier.size(12.dp))
        Text("Locational Phone", fontWeight = FontWeight.SemiBold, fontSize = 20.sp)
        Spacer(Modifier.size(8.dp))
        Text(said.ifEmpty { Pass.explain(pass) }, fontSize = 15.sp, color = secondary,
            textAlign = androidx.compose.ui.text.style.TextAlign.Center, modifier = Modifier.testTag("locked-text"))
        Spacer(Modifier.size(18.dp))
        OutlinedTextField(key, { key = it.uppercase().filter { c -> c.isLetterOrDigit() || c == '-' }.take(60) },
            label = { Text("Your key") }, singleLine = true, modifier = Modifier.fillMaxWidth().testTag("key"),
            keyboardOptions = KeyboardOptions(autoCorrectEnabled = false))
        Spacer(Modifier.size(12.dp))
        Button({
            busy = true
            scope.launch {
                val reason = Pass.activate(key)
                said = if (reason.isEmpty()) "" else Pass.explain(reason)
                busy = false
            }
        }, enabled = !busy && key.isNotBlank(), modifier = Modifier.fillMaxWidth().testTag("activate")) {
            Text(if (busy) "Checking…" else "Activate")
        }
        TextButton({ try { ctx.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW,
            android.net.Uri.parse(Pass.BUY_PAGE))) } catch (_: Exception) {} }) { Text("Get a key: \$5 a month") }
        if (pass.reason.isNotEmpty() && pass.reason != "license_needed") {
            TextButton({ busy = true; scope.launch { Pass.renewIfDue(); busy = false } }, enabled = !busy) { Text("Check again") }
        }
        Spacer(Modifier.size(18.dp))
        MockGuide()
    }
}

/** The step only the user can do: Developer options › Select mock location app › Locational. */
@Composable
private fun MockGuide() {
    val ctx = LocalContext.current
    var ready by remember { mutableStateOf(Engine.canMock()) }
    Column(Modifier.fillMaxWidth().background(card, RoundedCornerShape(10.dp)).padding(12.dp).testTag("mock-guide"),
        verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Mock location app", Modifier.weight(1f), fontWeight = FontWeight.SemiBold)
            Text(if (ready) "Locational ✓" else "Not chosen yet", color = if (ready) Color(0xFF34C759) else Color(0xFFFF9500))
        }
        if (!ready) {
            Text("1. Settings › About phone › tap «Build number» seven times.\n" +
                "2. Developer options › «Select mock location app» › Locational.", fontSize = 13.5.sp, color = secondary)
            Row {
                TextButton({ try { ctx.startActivity(Engine.developerOptions()) } catch (_: Exception) {} }) { Text("Open Developer options") }
                TextButton({ ready = Engine.canMock() }) { Text("Check") }
            }
        }
    }
}

@Composable
private fun SettingsPane(engine: EngineState) {
    val ctx = LocalContext.current
    var ready by remember { mutableStateOf(Engine.canMock()) }
    LazyColumn(Modifier.padding(horizontal = 16.dp)) {
        item { Section("How it works") }
        item {
            Column(Modifier.fillMaxWidth().background(card, RoundedCornerShape(10.dp)).padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("1. Turn on Developer options: Settings → About phone → tap «Build number» seven times.\n" +
                    "2. In Developer options: «Select mock location app» → Locational.\n" +
                    "3. Choose the place and the timer, then press «Change the location». «Return the real location» brings the real location back at once.",
                    fontSize = 14.sp)
                TextButton({ try { ctx.startActivity(Engine.developerOptions()) } catch (_: Exception) {} }) {
                    Text("Open Developer options")
                }
            }
        }
        item { Section("Check") }
        item {
            Column(Modifier.fillMaxWidth().background(card, RoundedCornerShape(10.dp)).padding(12.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Mock location app", Modifier.weight(1f))
                    Text(if (ready) "Locational" else "Not selected", color = if (ready) Color(0xFF34C759) else Color.Red,
                        modifier = Modifier.testTag("mock-state"))
                }
                TextButton({ ready = Engine.canMock() }) { Text("Check again") }
                Text(engine.status, fontSize = 13.sp, color = secondary)
                if (engine.lastError.isNotEmpty()) Text(engine.lastError, fontSize = 13.sp, color = Color.Red)
            }
        }
        item { Section("Log") }
        if (engine.log.isEmpty()) item { Hint("Nothing yet") }
        items(engine.log) { line ->
            Column(Modifier.fillMaxWidth().padding(vertical = 3.dp)) {
                Text(DateFormat.getTimeInstance(DateFormat.MEDIUM).format(Date(line.time)), fontSize = 11.sp, color = secondary)
                Text(line.text, fontSize = 13.sp, color = if (line.isError) Color.Red else Color.Black)
            }
        }
        item {
            Column(Modifier.padding(vertical = 16.dp).navigationBarsPadding()) {
                Text("Locational ${BuildConfig.VERSION_NAME}", fontSize = 12.sp, color = secondary)
                Text("Copyright (c) 2026 IbnKabed", fontSize = 11.sp, color = secondary)
            }
        }
    }
}
