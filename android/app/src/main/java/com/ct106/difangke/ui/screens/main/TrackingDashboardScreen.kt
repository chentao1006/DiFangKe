package com.ct106.difangke.ui.screens.main

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.DirectionsWalk
import androidx.compose.material.icons.filled.Speed
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import com.ct106.difangke.AppConfig
import com.ct106.difangke.service.LocationTrackingService
import com.tencent.tencentmap.mapsdk.maps.CameraUpdateFactory
import com.tencent.tencentmap.mapsdk.maps.TextureMapView
import com.tencent.tencentmap.mapsdk.maps.model.BitmapDescriptorFactory
import com.tencent.tencentmap.mapsdk.maps.model.LatLng
import com.tencent.tencentmap.mapsdk.maps.model.Marker
import com.tencent.tencentmap.mapsdk.maps.model.MarkerOptions
import com.tencent.tencentmap.mapsdk.maps.model.Polyline
import com.tencent.tencentmap.mapsdk.maps.model.PolylineOptions
import com.tencent.tencentmap.mapsdk.maps.model.CameraPosition
import com.tencent.tencentmap.mapsdk.maps.model.TencentMapGestureListener
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.util.Locale

/** Android-native counterpart of the iOS live footprint dashboard. */
@Composable
internal fun TrackingDashboardScreen(onClose: () -> Unit) {
    val trackingState by LocationTrackingService.stateFlow.collectAsState()
    // A dashboard reading is a presentation session, not the lifetime of the
    // current trip or stay. This mirrors iOS: closing the dashboard ends this
    // meter; reopening starts a clean one.
    val dashboardStartedAt = remember { System.currentTimeMillis() }
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) { while (true) { now = System.currentTimeMillis(); delay(1_000) } }
    val elapsed = (now - dashboardStartedAt).coerceAtLeast(0) / 1_000
    val speed = (when (val state = trackingState) {
        is LocationTrackingService.TrackingState.Tracking -> state.speed
        is LocationTrackingService.TrackingState.OngoingStay -> state.speed
        LocationTrackingService.TrackingState.Idle -> 0.0
    } * 3.6).coerceAtLeast(0.0)
    val dashboardPoints = remember { mutableStateListOf<LatLng>() }
    var highestSpeed by remember { mutableDoubleStateOf(0.0) }
    var confirmClose by remember { mutableStateOf(false) }
    LaunchedEffect(trackingState) {
        val point = when (val state = trackingState) {
            is LocationTrackingService.TrackingState.Tracking -> state.lat?.let { lat -> state.lon?.let { lon -> LatLng(lat, lon) } }
            is LocationTrackingService.TrackingState.OngoingStay -> LatLng(state.lat, state.lon)
            LocationTrackingService.TrackingState.Idle -> null
        }?.takeIf { it.latitude.isFinite() && it.longitude.isFinite() && it.latitude != 0.0 }
        if (point != null && dashboardPoints.lastOrNull() != point) {
            dashboardPoints += point
            // The dashboard does not need unbounded history; its route is a
            // live visual aid while the full trajectory remains in RawLocationStore.
            if (dashboardPoints.size > DashboardRoutePointLimit) dashboardPoints.removeAt(0)
        }
        highestSpeed = maxOf(highestSpeed, speed)
    }
    val routePoints = dashboardPoints.toList()
    val sessionDistanceMeters by produceState(0.0, routePoints) {
        value = withContext(Dispatchers.Default) {
            routePoints.zipWithNext().sumOf { (first, second) -> dashboardDistanceMeters(first, second) }
        }
    }
    val averageSpeed = if (elapsed > 0) sessionDistanceMeters / elapsed * 3.6 else 0.0

    val context = LocalContext.current
    val preferences = remember(context) { context.getSharedPreferences("dashboard_layout", Context.MODE_PRIVATE) }
    BoxWithConstraints(Modifier.fillMaxSize().background(Color.Black)) {
        val density = androidx.compose.ui.platform.LocalDensity.current
        val extentPx = with(density) { maxHeight.toPx() }
        val minMapPx = extentPx * 0.35f
        val maxMapPx = extentPx * 0.60f
        var dragMapPx by remember { mutableStateOf<Float?>(null) }
        val savedFraction = remember { preferences.getFloat("dashboardPortraitMapFraction", 0.5f) }
        val mapHeightPx = (dragMapPx ?: extentPx * savedFraction).coerceIn(minMapPx, maxMapPx)
        val mapHeight = with(density) { mapHeightPx.toDp() }
        Column(Modifier.fillMaxSize().background(Color.Black), verticalArrangement = Arrangement.spacedBy(0.dp)) {
            Box(Modifier.fillMaxWidth().height(mapHeight)) {
                DashboardRouteMap(routePoints, Modifier.fillMaxSize())
                IconButton(
                    onClick = { confirmClose = true },
                    modifier = Modifier.align(Alignment.TopStart).statusBarsPadding().padding(10.dp)
                        .clip(androidx.compose.foundation.shape.CircleShape)
                        .background(Color.Black.copy(alpha = 0.48f))
                ) { Icon(Icons.Default.Close, "退出仪表盘", tint = Color.White) }
                DashboardMapResizeHandle(
                    modifier = Modifier.align(Alignment.BottomCenter),
                    onDrag = { delta -> dragMapPx = (dragMapPx ?: mapHeightPx).plus(delta).coerceIn(minMapPx, maxMapPx) },
                    onDragEnd = {
                        dragMapPx?.let { preferences.edit().putFloat("dashboardPortraitMapFraction", it / extentPx).apply() }
                        dragMapPx = null
                    }
                )
            }
            Column(
                Modifier.fillMaxWidth().weight(1f).background(Color(0xFF041216)).padding(horizontal = 20.dp, vertical = 14.dp),
                verticalArrangement = Arrangement.SpaceBetween
            ) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
                    Text("—", color = Color.White.copy(alpha = 0.62f), fontSize = 24.sp, modifier = Modifier.weight(1f))
                    Text(formatDashboardDuration(elapsed), color = Color.White, fontSize = 42.sp, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.SemiBold)
                    DashboardInstrumentMetric("里程", String.format(Locale.CHINA, "%.2f", sessionDistanceMeters / 1_000.0), "km", Alignment.End, Modifier.weight(1f))
                }
                Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
                    DashboardSegmentSpeed(speed, Modifier.fillMaxWidth().height(150.dp))
                    Column(Modifier.align(Alignment.BottomCenter), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("km/h", color = Color.White.copy(alpha = 0.6f), style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.Bold)
                    }
                }
                Row(Modifier.fillMaxWidth()) {
                    DashboardInstrumentMetric("均速", String.format(Locale.CHINA, "%.1f", averageSpeed), "km/h", Alignment.Start, Modifier.weight(1f))
                    DashboardInstrumentMetric("海拔", "—", "m", Alignment.CenterHorizontally, Modifier.weight(1f))
                    DashboardInstrumentMetric("最高", String.format(Locale.CHINA, "%.1f", highestSpeed), "km/h", Alignment.End, Modifier.weight(1f))
                }
            }
            }
        }
    if (confirmClose) {
        AlertDialog(
            onDismissRequest = { confirmClose = false },
            title = { Text("退出仪表盘？") },
            text = { Text("关闭仪表盘不会停止后台足迹记录；你可以随时从足迹地图重新打开。") },
            dismissButton = { TextButton(onClick = { confirmClose = false }) { Text("继续查看") } },
            confirmButton = { TextButton(onClick = onClose) { Text("退出") } }
        )
    }
}

@Composable
private fun DashboardRouteMap(points: List<LatLng>, modifier: Modifier = Modifier) {
    val routeColor = MaterialTheme.colorScheme.primary
    val holder = remember { DashboardMapHolder() }
    AndroidView(
        factory = { context -> TextureMapView(context).apply { onResume() } },
        modifier = modifier,
        onRelease = { view -> view.onPause(); view.onDestroy() }
    ) { view ->
        val map = view.map
        if (!holder.gestureInstalled) {
            holder.gestureInstalled = true
            map.addTencentMapGestureListener(object : TencentMapGestureListener {
                override fun onDoubleTap(x: Float, y: Float) = false
                override fun onSingleTap(x: Float, y: Float) = false
                override fun onFling(x: Float, y: Float) = false
                override fun onScroll(x: Float, y: Float): Boolean {
                    val token = ++holder.followToken
                    view.postDelayed({
                        if (holder.followToken == token && view.isAttachedToWindow) {
                            holder.followToken = 0
                            holder.latest?.let { map.animateCamera(CameraUpdateFactory.newLatLngZoom(it, DashboardMapZoom)) }
                        }
                    }, AppConfig.DASHBOARD_FOLLOW_RESUME_MS)
                    return false
                }
                override fun onLongPress(x: Float, y: Float) = false
                override fun onDown(x: Float, y: Float) = false
                override fun onUp(x: Float, y: Float) = false
                override fun onTwoFingerMoveAgainst(
                    status: TencentMapGestureListener.TwoFingerMoveAgainstStatus?,
                    position: CameraPosition?
                ) = false
                override fun onMapStable() = Unit
            })
        }
        map.uiSettings.apply {
            isZoomControlsEnabled = false
            isMyLocationButtonEnabled = false
            isRotateGesturesEnabled = false
            isTiltGesturesEnabled = false
        }
        val latest = points.lastOrNull()
        if (holder.points != points) {
            holder.points = points
            holder.route?.remove()
            holder.route = points.takeIf { it.size > 1 }?.let {
                map.addPolyline(PolylineOptions().addAll(it).width(12f).color(routeColor.toArgb()))
            }
        }
        if (holder.latest != latest) {
            holder.latest = latest
            holder.marker?.remove()
            holder.marker = latest?.let {
                map.addMarker(MarkerOptions().position(it).anchor(0.5f, 0.5f)
                    .icon(BitmapDescriptorFactory.defaultMarker(BitmapDescriptorFactory.HUE_AZURE)))
            }
            if (holder.followToken == 0L) {
                latest?.let { map.animateCamera(CameraUpdateFactory.newLatLngZoom(it, DashboardMapZoom)) }
            }
        }
    }
}

private class DashboardMapHolder {
    var points: List<LatLng> = emptyList()
    var latest: LatLng? = null
    var marker: Marker? = null
    var route: Polyline? = null
    var gestureInstalled = false
    var followToken = 0L
}

private fun dashboardDistanceMeters(first: LatLng, second: LatLng): Double {
    val distance = FloatArray(1)
    android.location.Location.distanceBetween(first.latitude, first.longitude, second.latitude, second.longitude, distance)
    return distance[0].toDouble()
}

private const val DashboardRoutePointLimit = 1_200
private const val DashboardMapZoom = 16f

@Composable
private fun DashboardMapResizeHandle(modifier: Modifier, onDrag: (Float) -> Unit, onDragEnd: () -> Unit) {
    Box(
        modifier
            .fillMaxWidth()
            .height(26.dp)
            .background(Color.Black.copy(alpha = 0.44f))
            .pointerInput(Unit) {
                detectVerticalDragGestures(
                    onVerticalDrag = { change, amount -> change.consume(); onDrag(amount) },
                    onDragEnd = onDragEnd,
                    onDragCancel = onDragEnd
                )
            },
        contentAlignment = Alignment.Center
    ) {
        Box(Modifier.width(42.dp).height(4.dp).clip(androidx.compose.foundation.shape.RoundedCornerShape(4.dp)).background(Color.White.copy(alpha = 0.58f)))
    }
}

@Composable
private fun DashboardInstrumentMetric(
    label: String,
    value: String,
    unit: String,
    alignment: Alignment.Horizontal,
    modifier: Modifier = Modifier
) {
    Column(modifier, horizontalAlignment = alignment, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(label, color = Color.White.copy(alpha = 0.55f), style = MaterialTheme.typography.labelSmall)
        Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(value, color = Color.White, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.titleMedium)
            Text(unit, color = Color.White.copy(alpha = 0.55f), style = MaterialTheme.typography.labelSmall)
        }
    }
}

/** Android Canvas equivalent of iOS SegmentSpeed: three luminous seven-segment digits. */
@Composable
private fun DashboardSegmentSpeed(speed: Double, modifier: Modifier = Modifier) {
    val masks = intArrayOf(0x3f, 0x06, 0x5b, 0x4f, 0x66, 0x6d, 0x7d, 0x07, 0x7f, 0x6f)
    Canvas(modifier) {
        val number = speed.takeIf { it.isFinite() }?.toInt()?.coerceIn(0, 999)
        val digitWidth = size.height * 0.48f
        val digitHeight = size.height * 0.72f
        val gap = digitWidth * 0.16f
        val fullWidth = digitWidth * 3 + gap * 2
        val left = (size.width - fullWidth) / 2f
        val top = (size.height - digitHeight) / 2f
        fun segment(x: Float, y: Float, w: Float, h: Float, active: Boolean) {
            drawRoundRect(
                color = if (active) Color(0xFFFFFFFF) else Color.White.copy(alpha = 0.07f),
                topLeft = Offset(x, y), size = Size(w, h), cornerRadius = CornerRadius(h / 2)
            )
        }
        listOf(100, 10, 1).forEachIndexed { index, divisor ->
            val visible = number != null && (divisor == 1 || number >= divisor)
            val mask = if (visible) masks[(number / divisor) % 10] else 0
            val x = left + index * (digitWidth + gap)
            val thickness = digitWidth * 0.14f
            val vertical = (digitHeight - thickness * 3) / 2f
            segment(x + thickness, top, digitWidth - thickness * 2, thickness, mask and 0x01 != 0)
            segment(x + digitWidth - thickness, top + thickness, thickness, vertical, mask and 0x02 != 0)
            segment(x + digitWidth - thickness, top + thickness * 2 + vertical, thickness, vertical, mask and 0x04 != 0)
            segment(x + thickness, top + digitHeight - thickness, digitWidth - thickness * 2, thickness, mask and 0x08 != 0)
            segment(x, top + thickness * 2 + vertical, thickness, vertical, mask and 0x10 != 0)
            segment(x, top + thickness, thickness, vertical, mask and 0x20 != 0)
            segment(x + thickness, top + thickness + vertical, digitWidth - thickness * 2, thickness, mask and 0x40 != 0)
        }
    }
}

private fun formatDashboardDuration(totalSeconds: Long): String = "%02d:%02d:%02d".format(
    totalSeconds / 3_600, (totalSeconds % 3_600) / 60, totalSeconds % 60
)
