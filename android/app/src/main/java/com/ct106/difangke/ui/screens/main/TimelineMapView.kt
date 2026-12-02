@file:Suppress("DEPRECATION")

package com.ct106.difangke.ui.screens.main

import android.graphics.Bitmap
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.viewinterop.AndroidView
import com.ct106.difangke.AppConfig
import com.ct106.difangke.data.db.entity.PlaceEntity
import com.ct106.difangke.ui.components.FootprintMapMarker
import com.ct106.difangke.ui.components.PreparedFootprintMarker
import com.ct106.difangke.ui.components.addPreparedFootprintMarkers
import com.ct106.difangke.ui.components.prepareFootprintMarkers
import com.ct106.difangke.ui.components.addImportantPlaceCircles
import com.ct106.difangke.ui.share.GeoPoint
import com.tencent.tencentmap.mapsdk.maps.CameraUpdateFactory
import com.tencent.tencentmap.mapsdk.maps.TencentMap
import com.tencent.tencentmap.mapsdk.maps.TextureMapView
import com.tencent.tencentmap.mapsdk.maps.model.BitmapDescriptorFactory
import com.tencent.tencentmap.mapsdk.maps.model.CameraPosition
import com.tencent.tencentmap.mapsdk.maps.model.LatLng
import com.tencent.tencentmap.mapsdk.maps.model.LatLngBounds
import com.tencent.tencentmap.mapsdk.maps.model.Marker
import com.tencent.tencentmap.mapsdk.maps.model.MarkerOptions
import com.tencent.tencentmap.mapsdk.maps.model.PolylineOptions
import com.tencent.tencentmap.mapsdk.maps.model.TencentMapGestureListener
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Everything drawn on the home map. A new instance triggers one redraw. */
data class TimelineMapOverlays(
    val markers: List<FootprintMapMarker>,
    /** Route JSON arrays ([[lat,lon],...]); [0,0] separates segments. */
    val routes: List<String>,
    val places: List<PlaceEntity>
)

/**
 * A camera framing request. The map applies it once per distinct [key];
 * [skipMove] records the key without moving (iOS: dismissing a detail sheet
 * restores the timeline without jumping the camera).
 */
data class TimelineCameraFit(
    val key: String,
    val points: List<LatLng>,
    val singlePointZoom: Float = 15f,
    val skipMove: Boolean = false
)

/** Overlays with routes smoothed and pin bitmaps rendered off main; a new instance triggers one redraw. */
private class PreparedTimelineMapOverlays(
    val places: List<PlaceEntity>,
    val routes: List<List<List<LatLng>>>,
    /** Ordered, render-ready points for playback; assembled off main with routes. */
    val playbackCoordinates: List<LatLng>,
    /** Optional persisted timestamps, aligned with [playbackCoordinates]. */
    val playbackTimesMillis: List<Long?>,
    /** Delay after each playback sample, calculated from [playbackTimesMillis] off main. */
    val playbackDelaysMillis: List<Long>,
    val markers: List<PreparedFootprintMarker>
)

private class TimelineMapHolder {
    var lastPrepared: PreparedTimelineMapOverlays? = null
    var userMarker: Marker? = null
    var lastFitKey: String? = null
    var lastFollowRequest: Int = 0
    var lastPlaybackRequest: Int = 0
    var lastUser: LatLng? = null
    var lastDark: Boolean? = null
    var lastBottomPadding: Int = -1
    var gestureInstalled = false
    var onUserPan: () -> Unit = {}
    var onMarkerClick: (String) -> Unit = {}
}

/**
 * Full-screen Tencent map behind the home timeline sheet (iOS
 * ContinuousTimelineView.mapContent). Redraws only when overlays change, frames
 * the camera per [cameraFit] with the sheet height as bottom padding, and
 * reports user pans so the caller can collapse the sheet. A maximized timeline
 * can keep overlays current while [suspendCameraUpdates] freezes the hidden map.
 */
@Composable
fun TimelineMapView(
    overlays: TimelineMapOverlays,
    cameraFit: TimelineCameraFit?,
    bottomPaddingPx: Int,
    suspendCameraUpdates: Boolean,
    userLocation: LatLng?,
    isFollowingUser: Boolean,
    followUserRequest: Int,
    playbackRequest: Int,
    playbackCancelRequest: Int,
    photoBitmaps: Map<String, Bitmap>,
    onPlaybackStateChange: (Boolean) -> Unit = {},
    onRoutePrepared: (List<GeoPoint>) -> Unit = {},
    onUserPan: () -> Unit,
    onMarkerClick: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    val holder = remember { TimelineMapHolder() }
    val mapView = remember { mutableStateOf<TextureMapView?>(null) }
    holder.onUserPan = onUserPan
    holder.onMarkerClick = onMarkerClick
    val isDark = isSystemInDarkTheme()
    val routeColor = MaterialTheme.colorScheme.primary.toArgb()
    val prepared by produceState<PreparedTimelineMapOverlays?>(null, overlays, photoBitmaps, isDark) {
        value = withContext(Dispatchers.Default) {
            val timedPoints = overlays.routes.flatMap(::parseTimelinePlaybackPoints)
            val routes = overlays.routes.map(::prepareSmoothedTimelineRoute)
            PreparedTimelineMapOverlays(
                places = overlays.places,
                routes = routes,
                // Keep playback samples aligned with timestamps. Routes above
                // remain independently smoothed for visual rendering.
                playbackCoordinates = timedPoints.map { it.coordinate },
                playbackTimesMillis = timedPoints.map { it.timestampMillis },
                playbackDelaysMillis = timelinePlaybackDelays(timedPoints.map { it.timestampMillis }),
                markers = if (overlays.markers.isEmpty()) emptyList()
                else prepareFootprintMarkers(overlays.markers, isDark, photoBitmaps)
            )
        }
    }
    LaunchedEffect(prepared?.playbackCoordinates) {
        onRoutePrepared(prepared?.playbackCoordinates.orEmpty().map { GeoPoint(it.latitude, it.longitude) })
    }
    // Geometry is parsed and smoothed by [prepared] off main. This effect only
    // drives the SDK marker and the visible, animated camera movement.
    val currentMapView = mapView.value
    // Changing [playbackCancelRequest] cancels the running effect. Its finally
    // block removes the marker and returns the UI to the non-playback state.
    LaunchedEffect(playbackRequest, playbackCancelRequest, prepared, currentMapView) {
        if (playbackRequest == 0 || playbackRequest == holder.lastPlaybackRequest) return@LaunchedEffect
        val map = currentMapView?.map ?: return@LaunchedEffect
        val route = prepared?.playbackCoordinates.orEmpty()
        if (route.size < 2) return@LaunchedEffect
        holder.lastPlaybackRequest = playbackRequest
        onPlaybackStateChange(true)
        // Day playback first takes over the map: frame the full route above
        // the collapsed timeline, then start moving the marker and camera.
        // Without this handoff the marker appears to animate in place in the
        // current browsing viewport.
        applyFit(
            map = map,
            view = currentMapView,
            fit = TimelineCameraFit(key = "playback:$playbackRequest", points = route),
            bottomPaddingPx = 0,
            density = currentMapView.resources.displayMetrics.density
        )
        kotlinx.coroutines.delay(320L)
        val marker = map.addMarker(
            MarkerOptions().position(route.first()).anchor(0.5f, 0.5f)
                .icon(BitmapDescriptorFactory.defaultMarker(BitmapDescriptorFactory.HUE_AZURE))
                .zIndex(300f)
        )
        val step = maxOf(1, route.size / AppConfig.ROUTE_PLAYBACK_MAX_FRAMES)
        val delays = prepared?.playbackDelaysMillis.orEmpty()
        try {
            route.indices.step(step).forEach { index ->
                marker.position = route[index]
                map.animateCamera(CameraUpdateFactory.newLatLng(route[index]))
                val nextIndex = minOf(route.lastIndex, index + step)
                val delayMillis = if (delays.isEmpty()) AppConfig.ROUTE_PLAYBACK_FRAME_INTERVAL_MS else
                    delays.subList(index.coerceAtMost(delays.lastIndex), nextIndex.coerceAtMost(delays.size)).sum()
                        .coerceAtLeast(AppConfig.ROUTE_PLAYBACK_FRAME_INTERVAL_MS)
                kotlinx.coroutines.delay(delayMillis)
            }
        } finally {
            marker.remove()
            onPlaybackStateChange(false)
        }
    }
    AndroidView(
        factory = { ctx -> TextureMapView(ctx).apply {
            onResume()
            mapView.value = this
        } },
        modifier = modifier,
        onRelease = { view ->
            view.onPause()
            view.onDestroy()
        }
    ) { view ->
        val map = view.map
        if (!holder.gestureInstalled) {
            holder.gestureInstalled = true
            map.uiSettings.apply {
                isZoomControlsEnabled = false
                isMyLocationButtonEnabled = false
                isRotateGesturesEnabled = false
                isTiltGesturesEnabled = false
                isScrollGesturesEnabled = true
                isZoomGesturesEnabled = true
            }
            map.addTencentMapGestureListener(object : TencentMapGestureListener {
                override fun onDoubleTap(x: Float, y: Float) = false
                override fun onSingleTap(x: Float, y: Float) = false
                override fun onFling(x: Float, y: Float) = false
                override fun onScroll(x: Float, y: Float): Boolean {
                    view.post { holder.onUserPan() }
                    return false
                }
                override fun onLongPress(x: Float, y: Float) = false
                override fun onDown(x: Float, y: Float) = false
                override fun onUp(x: Float, y: Float) = false
                override fun onTwoFingerMoveAgainst(
                    status: TencentMapGestureListener.TwoFingerMoveAgainstStatus?,
                    position: CameraPosition?
                ) = false
                override fun onMapStable() {}
            })
        }
        if (holder.lastDark != isDark) {
            holder.lastDark = isDark
            map.mapType = if (isDark) TencentMap.MAP_TYPE_DARK else TencentMap.MAP_TYPE_NORMAL
        }

        val current = prepared
        val needsRedraw = current != null && holder.lastPrepared !== current
        if (needsRedraw && current != null) {
            holder.lastPrepared = current
            map.clear()
            holder.userMarker = null
            map.addImportantPlaceCircles(current.places)
            current.routes.forEach { addSmoothedTimelineRoute(map, it, routeColor) }
            if (current.markers.isNotEmpty()) {
                map.addPreparedFootprintMarkers(
                    current.markers,
                    onMarkerClick = { id -> holder.onMarkerClick(id) }
                )
            }
        }
        // The user marker moves on every GPS fix; update it alone instead of redrawing everything.
        val userChanged = holder.lastUser != userLocation
        if (needsRedraw || userChanged) {
            holder.lastUser = userLocation
            holder.userMarker?.remove()
            holder.userMarker = userLocation?.let {
                map.addMarker(
                    MarkerOptions()
                        .position(it)
                        .anchor(0.5f, 0.5f)
                        .icon(BitmapDescriptorFactory.defaultMarker(BitmapDescriptorFactory.HUE_AZURE))
                        .zIndex(200f)
                        .title("当前位置")
                )
            }
        }

        val density = view.context.resources.displayMetrics.density
        holder.lastBottomPadding = bottomPaddingPx

        if (!suspendCameraUpdates && followUserRequest != holder.lastFollowRequest && userLocation != null) {
            holder.lastFollowRequest = followUserRequest
            map.animateCamera(CameraUpdateFactory.newLatLngZoom(userLocation, 15f))
        } else if (!suspendCameraUpdates && isFollowingUser && userLocation != null && (needsRedraw || userChanged)) {
            map.animateCamera(CameraUpdateFactory.newLatLng(userLocation))
        }

        val fit = cameraFit
        if (!suspendCameraUpdates && fit != null && fit.key != holder.lastFitKey && fit.points.isNotEmpty()) {
            holder.lastFitKey = fit.key
            if (!fit.skipMove && !isFollowingUser) {
                val apply = {
                    applyFit(map, view, fit, bottomPaddingPx, density)
                }
                if (view.width > 0 && view.height > 0) apply() else map.addOnMapLoadedCallback { apply() }
            }
        } else if (fit != null && fit.points.isEmpty()) {
            // Wait for data before consuming this key.
        }
    }
}

/** A route point with its optional persisted epoch-millis timestamp. */
internal data class TimelinePlaybackPoint(val coordinate: LatLng, val timestampMillis: Long?)

/** Parses the same legacy route shapes as [parseRouteSegments], preserving time when present. */
internal fun parseTimelinePlaybackPoints(pointsJson: String?): List<TimelinePlaybackPoint> {
    if (pointsJson.isNullOrBlank()) return emptyList()
    return runCatching {
        val array = org.json.JSONArray(pointsJson)
        buildList {
            for (i in 0 until array.length()) {
                val item = array.optJSONArray(i)
                val objectItem = if (item == null) array.optJSONObject(i) else null
                val first = if (item != null) item.optDouble(0, Double.NaN) else
                    objectItem?.let { it.optDouble("lat", it.optDouble("latitude", Double.NaN)) } ?: Double.NaN
                val second = if (item != null) item.optDouble(1, Double.NaN) else
                    objectItem?.let { it.optDouble("lon", it.optDouble("longitude", Double.NaN)) } ?: Double.NaN
                if (!first.isFinite() || !second.isFinite() || (first == 0.0 && second == 0.0)) continue
                val timestamp = when {
                    item != null && item.length() >= 3 -> normalizeTimelineTimestamp(item.optDouble(2, Double.NaN))
                    objectItem?.has("timestamp") == true -> normalizeTimelineTimestamp(objectItem.optDouble("timestamp", Double.NaN))
                    else -> null
                }
                val coordinate = if (kotlin.math.abs(first) > 90.0) LatLng(second, first) else LatLng(first, second)
                add(TimelinePlaybackPoint(coordinate, timestamp))
            }
        }
    }.getOrDefault(emptyList())
}

private fun normalizeTimelineTimestamp(raw: Double): Long? = when {
    !raw.isFinite() || raw <= 0 -> null
    raw > 1e11 -> raw.toLong()
    raw >= 1e9 -> (raw * 1_000).toLong()
    else -> ((raw + 978_307_200.0) * 1_000).toLong()
}

/** Keeps the configured short preview duration while retaining recorded relative timing. */
internal fun timelinePlaybackDelays(times: List<Long?>): List<Long> {
    if (times.size < 2) return emptyList()
    val fallback = AppConfig.ROUTE_PLAYBACK_FRAME_INTERVAL_MS
    val validDeltas = times.zipWithNext().map { (start, end) ->
        if (start != null && end != null && end > start) end - start else null
    }
    val total = validDeltas.filterNotNull().sum().takeIf { it > 0 } ?: return List(times.size) { fallback }
    val targetTotal = AppConfig.ROUTE_PLAYBACK_MAX_FRAMES * fallback
    return validDeltas.map { delta ->
        if (delta == null) fallback else (delta.toDouble() / total * targetTotal)
            .toLong().coerceIn(16L, 1_000L)
    } + fallback
}

private fun applyFit(
    map: TencentMap,
    view: TextureMapView,
    fit: TimelineCameraFit,
    bottomPaddingPx: Int,
    density: Float
) {
    val side = (40 * density).toInt()
    val top = (72 * density).toInt()
    val bottom = (bottomPaddingPx + 24 * density).toInt().coerceAtMost((view.height * 0.85f).toInt())
    runCatching {
        if (fit.points.size == 1 || spanMeters(fit.points) < 150f) {
            val center = centerOf(fit.points)
            // Offset the target so the point sits in the visible area above the sheet.
            map.setPadding(0, 0, 0, bottom)
            map.animateCamera(CameraUpdateFactory.newLatLngZoom(center, fit.singlePointZoom))
            return
        }
        val bounds = LatLngBounds.builder().apply { fit.points.forEach { include(it) } }.build()
        // iOS skips tiny camera adjustments: if everything is already in view
        // and occupies a reasonable part of it, leave the camera alone.
        val visible = runCatching { map.projection.visibleRegion.latLngBounds }.getOrNull()
        if (visible != null && fit.points.all { visible.contains(it) }) {
            val ratio = bounds.latitudeSpan / visible.latitudeSpan.coerceAtLeast(1e-9)
            if (ratio > 0.35) return
        }
        map.setPadding(0, 0, 0, 0)
        map.animateCamera(CameraUpdateFactory.newLatLngBoundsRect(bounds, side, side, top, bottom))
    }
}

private fun centerOf(points: List<LatLng>): LatLng =
    LatLng(points.map { it.latitude }.average(), points.map { it.longitude }.average())

private fun spanMeters(points: List<LatLng>): Float {
    if (points.size < 2) return 0f
    val minLat = points.minOf { it.latitude }
    val maxLat = points.maxOf { it.latitude }
    val minLon = points.minOf { it.longitude }
    val maxLon = points.maxOf { it.longitude }
    val result = FloatArray(1)
    android.location.Location.distanceBetween(minLat, minLon, maxLat, maxLon, result)
    return result[0]
}

/** Parses a route JSON array into segments split by [0,0] separators. */
internal fun parseRouteSegments(pointsJson: String?): List<List<LatLng>> {
    if (pointsJson.isNullOrBlank()) return emptyList()
    return runCatching {
        val array = org.json.JSONArray(pointsJson)
        val segments = mutableListOf<MutableList<LatLng>>()
        var current = mutableListOf<LatLng>()
        for (i in 0 until array.length()) {
            val p = array.optJSONArray(i)
            val lat: Double
            val lon: Double
            if (p != null) {
                lat = p.optDouble(0, Double.NaN)
                lon = p.optDouble(1, Double.NaN)
            } else {
                val o = array.optJSONObject(i) ?: continue
                lat = o.optDouble("lat", o.optDouble("latitude", Double.NaN))
                lon = o.optDouble("lon", o.optDouble("longitude", Double.NaN))
            }
            if (!lat.isFinite() || !lon.isFinite()) continue
            if (lat == 0.0 && lon == 0.0) {
                if (current.isNotEmpty()) {
                    segments.add(current)
                    current = mutableListOf()
                }
            } else {
                // Some legacy rows store [lon, lat].
                current.add(if (kotlin.math.abs(lat) > 90.0) LatLng(lon, lat) else LatLng(lat, lon))
            }
        }
        if (current.isNotEmpty()) segments.add(current)
        segments as List<List<LatLng>>
    }.getOrDefault(emptyList())
}

/** Distance-filtered, moving-average + Catmull-Rom smoothed polyline (as the old MiniMapView). */
internal fun smoothTimelineRoute(segment: List<LatLng>): List<LatLng> {
    if (segment.size < 2) return segment
    val filtered = mutableListOf(segment.first())
    val result = FloatArray(1)
    for (i in 1 until segment.size - 1) {
        val prev = filtered.last()
        val curr = segment[i]
        android.location.Location.distanceBetween(prev.latitude, prev.longitude, curr.latitude, curr.longitude, result)
        if (result[0] > 4f) filtered.add(curr)
    }
    filtered.add(segment.last())
    val averaged = filtered.indices.map { i ->
        if (i == 0 || i == filtered.lastIndex) filtered[i] else {
            val s = maxOf(0, i - 2)
            val e = minOf(filtered.lastIndex, i + 2)
            val window = filtered.subList(s, e + 1)
            LatLng(window.map { it.latitude }.average(), window.map { it.longitude }.average())
        }
    }
    if (averaged.size < 3) return averaged
    val out = mutableListOf<LatLng>()
    val granularity = 10
    for (i in 0 until averaged.size - 1) {
        val p0 = averaged[maxOf(i - 1, 0)]
        val p1 = averaged[i]
        val p2 = averaged[i + 1]
        val p3 = averaged[minOf(i + 2, averaged.lastIndex)]
        for (step in 0 until granularity) {
            val t = step / granularity.toDouble()
            val t2 = t * t
            val t3 = t2 * t
            fun cr(a: Double, b: Double, c: Double, d: Double) =
                0.5 * ((2 * b) + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3)
            out.add(LatLng(cr(p0.latitude, p1.latitude, p2.latitude, p3.latitude), cr(p0.longitude, p1.longitude, p2.longitude, p3.longitude)))
        }
    }
    out.add(averaged.last())
    return out
}

/** Parses and smooths a route JSON; pure geometry, call from a background dispatcher. */
internal fun prepareSmoothedTimelineRoute(pointsJson: String): List<List<LatLng>> =
    parseRouteSegments(pointsJson).map(::smoothTimelineRoute).filter { it.size >= 2 }

/** Adds segments produced by [prepareSmoothedTimelineRoute]; map mutation only (main thread). */
internal fun addSmoothedTimelineRoute(map: TencentMap, segments: List<List<LatLng>>, color: Int) {
    segments.forEach { map.addPolyline(PolylineOptions().addAll(it).width(12f).color(color)) }
}

internal fun drawSmoothedTimelineRoute(map: TencentMap, pointsJson: String, color: Int) {
    addSmoothedTimelineRoute(map, prepareSmoothedTimelineRoute(pointsJson), color)
}
