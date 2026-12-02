package com.ct106.difangke.ui.share

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.view.Surface
import com.ct106.difangke.AppConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID

internal enum class RouteVideoAspect(val label: String) { PORTRAIT("竖版 9:16"), LANDSCAPE("横版 16:9") }
internal enum class RouteVideoTheme(val label: String) { DARK("深色"), LIGHT("浅色") }
internal enum class RouteVideoCameraMode(val label: String) { OVERVIEW("全览路线"), FOLLOW("跟随路线") }
internal data class RouteVideoExportOptions(
    val aspect: RouteVideoAspect = RouteVideoAspect.PORTRAIT,
    val theme: RouteVideoTheme = RouteVideoTheme.DARK,
    val cameraMode: RouteVideoCameraMode = RouteVideoCameraMode.OVERVIEW
)

/**
 * Native, offline route-video encoder. It deliberately uses the same Mercator
 * projection as share cards, so an unavailable network/static map never blocks
 * export. Callers provide already prepared route coordinates off the UI thread.
 */
internal object RouteVideoExporter {
    suspend fun export(
        context: Context,
        route: List<GeoPoint>,
        title: String,
        options: RouteVideoExportOptions = RouteVideoExportOptions()
    ): File? = withContext(Dispatchers.IO) {
        val points = route.filter { it.isRenderable }
        if (points.size < 2) return@withContext null
        val file = File(File(context.cacheDir, "share").apply { mkdirs() }, "difangke-route-${UUID.randomUUID()}.mp4")
        runCatching {
            val width = if (options.aspect == RouteVideoAspect.PORTRAIT) AppConfig.ROUTE_VIDEO_WIDTH else AppConfig.ROUTE_VIDEO_HEIGHT
            val height = if (options.aspect == RouteVideoAspect.PORTRAIT) AppConfig.ROUTE_VIDEO_HEIGHT else AppConfig.ROUTE_VIDEO_WIDTH
            val frameRate = AppConfig.ROUTE_VIDEO_FRAME_RATE
            val frameCount = AppConfig.ROUTE_VIDEO_DURATION_SECONDS * frameRate
            val projection = MercatorProjection.fitting(
                points, width, height, 1,
                spanMultiplier = AppConfig.ROUTE_VIDEO_OVERVIEW_SPAN_MULTIPLIER,
                minimumSpan = AppConfig.ROUTE_VIDEO_OVERVIEW_MINIMUM_SPAN
            )
                ?: return@runCatching null
            val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                setInteger(MediaFormat.KEY_BIT_RATE, AppConfig.ROUTE_VIDEO_BIT_RATE)
                setInteger(MediaFormat.KEY_FRAME_RATE, frameRate)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            }
            val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            val surface = codec.createInputSurface()
            val muxer = MediaMuxer(file.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            codec.start()
            val info = MediaCodec.BufferInfo()
            var track = -1
            var muxerStarted = false
            fun drain(end: Boolean) {
                if (end) codec.signalEndOfInputStream()
                var emptyPolls = 0
                while (true) when (val output = codec.dequeueOutputBuffer(info, 10_000)) {
                    MediaCodec.INFO_TRY_AGAIN_LATER -> {
                        if (!end || ++emptyPolls >= 100) return
                    }
                    MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        track = muxer.addTrack(codec.outputFormat); muxer.start(); muxerStarted = true
                    }
                    else -> if (output >= 0) {
                        codec.getOutputBuffer(output)?.let { buffer ->
                            if (info.size > 0 && muxerStarted && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                                buffer.position(info.offset)
                                buffer.limit(info.offset + info.size)
                                muxer.writeSampleData(track, buffer, info)
                            }
                        }
                        codec.releaseOutputBuffer(output, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                    }
                }
            }
            try {
                repeat(frameCount) { frame ->
                    val progress = frame.toFloat() / (frameCount - 1).coerceAtLeast(1)
                    val frameProjection = if (options.cameraMode == RouteVideoCameraMode.OVERVIEW) projection else {
                        followProjection(points, (progress * points.lastIndex).toInt(), width, height) ?: projection
                    }
                    val canvas = surface.lockCanvas(null)
                    drawFrame(canvas, frameProjection, points, title, progress, options.theme, options.cameraMode)
                    surface.unlockCanvasAndPost(canvas)
                    drain(false)
                }
                drain(true)
            } finally {
                runCatching { codec.stop() }
                codec.release()
                surface.release()
                if (muxerStarted) runCatching { muxer.stop() }
                muxer.release()
            }
            file
        }.getOrElse {
            file.delete()
            null
        }
    }

    /** A local route window gives the moving marker a continuous, native map-follow feel. */
    private fun followProjection(points: List<GeoPoint>, index: Int, width: Int, height: Int): MercatorProjection? {
        val radius = maxOf(12, points.size / 16)
        val start = (index - radius).coerceAtLeast(0)
        val end = (index + radius + 1).coerceAtMost(points.size)
        return MercatorProjection.fitting(
            points.subList(start, end), width, height, 1,
            spanMultiplier = AppConfig.ROUTE_VIDEO_FOLLOW_SPAN_MULTIPLIER,
            minimumSpan = AppConfig.ROUTE_VIDEO_FOLLOW_MINIMUM_SPAN
        )
    }

    private fun drawFrame(
        canvas: Canvas,
        projection: MercatorProjection,
        points: List<GeoPoint>,
        title: String,
        progress: Float,
        theme: RouteVideoTheme,
        cameraMode: RouteVideoCameraMode
    ) {
        val dark = theme == RouteVideoTheme.DARK
        canvas.drawColor(if (dark) Color.rgb(18, 28, 39) else Color.rgb(240, 245, 248))
        val line = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = if (dark) Color.rgb(58, 166, 255) else Color.rgb(0, 132, 220); strokeWidth = 9f; style = Paint.Style.STROKE; strokeCap = Paint.Cap.ROUND }
        val path = Path()
        val markerIndex = (progress * (points.lastIndex)).toInt().coerceIn(0, points.lastIndex)
        val pathEnd = if (cameraMode == RouteVideoCameraMode.FOLLOW) markerIndex else points.lastIndex
        points.take(pathEnd + 1).forEachIndexed { index, point ->
            projection.point(point).let { if (index == 0) path.moveTo(it.x, it.y) else path.lineTo(it.x, it.y) }
        }
        canvas.drawPath(path, line)
        val marker = projection.point(points[markerIndex])
        canvas.drawCircle(marker.x, marker.y, 15f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = if (dark) Color.WHITE else Color.rgb(24, 38, 48) })
        canvas.drawCircle(marker.x, marker.y, 9f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.rgb(58, 166, 255) })
        canvas.drawText(title.take(42), 36f, 70f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = if (dark) Color.WHITE else Color.rgb(20, 31, 40); textSize = 34f })
    }
}
