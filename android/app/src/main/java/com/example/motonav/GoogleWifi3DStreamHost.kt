package com.example.motonav

import android.app.Presentation
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.view.WindowManager
import android.widget.FrameLayout
import com.google.android.gms.maps.CameraUpdateFactory
import com.google.android.gms.maps.GoogleMap
import com.google.android.gms.maps.MapView
import com.google.android.gms.maps.model.CameraPosition
import com.google.android.gms.maps.model.LatLng
import com.google.android.gms.maps.model.MapStyleOptions
import com.google.android.gms.maps.model.MarkerOptions
import com.google.android.gms.maps.model.Polyline
import com.google.android.gms.maps.model.PolylineOptions
import java.io.ByteArrayOutputStream
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.sin

/**
 * v46：海外 Google 原生 3D Wi-Fi 推屏宿主（466×466 @ ~20fps 丝滑无卡顿）：
 * - 引入与国内 [Wifi3DStreamHost] 一致的 30Hz 独立相机插值循环（`CAMERA_TICK_MS = 33L` + 沿路线速度外推 + 临界阻尼航向 + `moveCamera`），
 *   彻底告别原先 180ms `animateCamera` 频繁打断导致的低帧率与卡顿；
 * - 路线已走/前方折线仅在行驶距离推进 ≥18m 且非急转弯时局部刷新，避免每 180ms 重传整条折线阻塞 GL 线程；
 * - 编码端复用 `streamBmp` / `streamCanvas`，零逐帧 Bitmap 分配与 GC 抖动。
 */
object GoogleWifi3DStreamHost {
    private const val SIDE = 466
    private const val MAP_VIEW_H = 546
    private const val CAMERA_TICK_MS = 33L    // 30Hz 丝滑相机驱动
    private const val TARGET_FRAME_MS = 38L   // 避开 60Hz vsync 混叠，稳定 ~20fps
    private const val JPEG_QUALITY = 70

    @Volatile private var running = false
    val isRunning: Boolean get() = running
    @Volatile private var streamSide = 466

    private val mainHandler = Handler(Looper.getMainLooper())
    private var encodeThread: HandlerThread? = null
    private var encodeHandler: Handler? = null
    private var reader: ImageReader? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var presentation: Presentation? = null
    private var mapView: MapView? = null
    private var googleMap: GoogleMap? = null
    private var hudView: RoundHudOverlayView? = null
    private var pastPoly: Polyline? = null
    private var aheadPoly: Polyline? = null
    private var routeLatLngs: List<LatLng> = emptyList()
    private var routeCumM: DoubleArray = DoubleArray(0)
    private var routeTotalM: Double = 0.0
    private var lastPolyRedrawM: Double = -100.0
    private var lastNearIdx: Int = 0
    private var appContextRef: Context? = null

    // 30Hz 平滑相机状态（速度外推 + 沿路线贴合 + 临界阻尼航向）
    private var poseInit = false
    private var curLat = 0.0
    private var curLng = 0.0
    private var curBearing = 0f
    private var bearingVel = 0f
    private var curZoom = 17.6f
    private var anchorLat = 0.0
    private var anchorLng = 0.0
    private var anchorBearing = 0f
    private var anchorSpeedMps = 0.0
    private var anchorAtMs = 0L
    private var anchorOnRoute = false
    private var anchorRouteM = 0.0
    private var lastTickAtMs = 0L

    private var lastFrameAtMs = 0L
    private var curNight: Boolean? = null
    private var curThemeKey: String? = null
    @Volatile private var isSatelliteMode = false
    private var curBitmap: Bitmap? = null
    private var streamBmp: Bitmap? = null
    private var streamCanvas: Canvas? = null
    private val copyPaint = Paint()
    private val scalePaint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val srcFullRect = Rect(0, 0, SIDE, SIDE)
    private val dstStreamRect = Rect(0, 0, SIDE, SIDE)
    private val jpegOut = ByteArrayOutputStream(24 * 1024)

    private const val DARK_STYLE = """[
      {"elementType":"geometry","stylers":[{"color":"#171d29"}]},
      {"elementType":"labels.text.stroke","stylers":[{"color":"#171d29"}]},
      {"elementType":"labels.text.fill","stylers":[{"color":"#9aa7bd"}]},
      {"featureType":"poi","elementType":"labels.text.fill","stylers":[{"color":"#6f7e96"}]},
      {"featureType":"road","elementType":"geometry","stylers":[{"color":"#2e384b"}]},
      {"featureType":"road.arterial","elementType":"geometry","stylers":[{"color":"#3a4861"}]},
      {"featureType":"road.highway","elementType":"geometry","stylers":[{"color":"#4c6387"}]},
      {"featureType":"water","elementType":"geometry","stylers":[{"color":"#0f2438"}]},
      {"featureType":"landscape.natural","elementType":"geometry","stylers":[{"color":"#192d28"}]},
      {"featureType":"poi.park","elementType":"geometry","stylers":[{"color":"#1c382f"}]}
    ]"""

    private val cameraTicker = object : Runnable {
        override fun run() {
            if (!running) return
            stepSmoothCamera()
            mainHandler.postDelayed(this, CAMERA_TICK_MS)
        }
    }

    private fun buildRouteCum(pts: List<LatLng>) {
        routeLatLngs = pts
        val cum = DoubleArray(pts.size)
        var acc = 0.0
        for (i in 1 until pts.size) {
            val a = pts[i - 1]
            val b = pts[i]
            val cosLat = cos(Math.toRadians((a.latitude + b.latitude) * 0.5)).coerceAtLeast(0.2)
            val dx = (b.longitude - a.longitude) * 111320.0 * cosLat
            val dy = (b.latitude - a.latitude) * 110574.0
            acc += hypot(dx, dy)
            cum[i] = acc
        }
        routeCumM = cum
        routeTotalM = acc
        lastPolyRedrawM = -100.0
        lastNearIdx = 0
    }

    private fun pointAlongRoute(distM: Double): LatLng? {
        val pts = routeLatLngs
        val cum = routeCumM
        if (pts.size < 2 || cum.size != pts.size) return null
        val d = distM.coerceIn(0.0, routeTotalM)
        var lo = 0
        var hi = pts.size - 2
        while (lo < hi) {
            val mid = (lo + hi + 1) ushr 1
            if (cum[mid] <= d) lo = mid else hi = mid - 1
        }
        val segLen = (cum[lo + 1] - cum[lo]).coerceAtLeast(1e-4)
        val t = ((d - cum[lo]) / segLen).coerceIn(0.0, 1.0)
        val a = pts[lo]
        val b = pts[lo + 1]
        return LatLng(a.latitude + (b.latitude - a.latitude) * t, a.longitude + (b.longitude - a.longitude) * t)
    }

    private fun projectOnRoute(lat: Double, lng: Double): Triple<Double, Double, Int> {
        val pts = routeLatLngs
        val cum = routeCumM
        if (pts.size < 2 || cum.size != pts.size) return Triple(0.0, Double.MAX_VALUE, 0)
        val cosLat = cos(Math.toRadians(lat)).coerceAtLeast(0.2)
        var bestDistSq = Double.MAX_VALUE
        var bestM = 0.0
        var bestIdx = lastNearIdx.coerceIn(0, pts.size - 2)
        val start = (bestIdx - 30).coerceAtLeast(0)
        val end = (bestIdx + 120).coerceAtMost(pts.size - 2)
        fun scanRange(s: Int, e: Int) {
            for (i in s..e) {
                val a = pts[i]; val b = pts[i + 1]
                val ax = (a.longitude - lng) * 111320.0 * cosLat
                val ay = (a.latitude - lat) * 110574.0
                val bx = (b.longitude - lng) * 111320.0 * cosLat
                val by = (b.latitude - lat) * 110574.0
                val vx = bx - ax; val vy = by - ay
                val lenSq = vx * vx + vy * vy
                val t = if (lenSq > 0.01) ((-ax * vx - ay * vy) / lenSq).coerceIn(0.0, 1.0) else 0.0
                val px = ax + vx * t; val py = ay + vy * t
                val dSq = px * px + py * py
                if (dSq < bestDistSq) {
                    bestDistSq = dSq
                    bestM = cum[i] + (cum[i + 1] - cum[i]) * t
                    bestIdx = i
                }
            }
        }
        scanRange(start, end)
        if (bestDistSq > 45.0 * 45.0) scanRange(0, pts.size - 2)
        return Triple(bestM, bestDistSq, bestIdx)
    }

    private fun shortestDelta(from: Float, to: Float): Float {
        var d = (to - from) % 360f
        if (d > 180f) d -= 360f
        if (d < -180f) d += 360f
        return d
    }

    private fun stepSmoothCamera() {
        val gm = googleMap ?: return
        if (!poseInit) return
        val now = SystemClock.elapsedRealtime()
        val dt = ((now - lastTickAtMs) / 1000.0).coerceIn(0.008, 0.12)
        lastTickAtMs = now
        val elapsed = ((now - anchorAtMs) / 1000.0).coerceIn(0.0, 1.8)

        val targetLat: Double
        val targetLng: Double
        if (anchorOnRoute && anchorSpeedMps > 0.4) {
            val ext = pointAlongRoute(anchorRouteM + anchorSpeedMps * elapsed)
            if (ext != null) {
                targetLat = ext.latitude; targetLng = ext.longitude
            } else {
                targetLat = anchorLat; targetLng = anchorLng
            }
        } else if (anchorSpeedMps > 0.4) {
            val rad = Math.toRadians(anchorBearing.toDouble())
            val cosLat = cos(Math.toRadians(anchorLat)).coerceAtLeast(0.2)
            targetLat = anchorLat + (anchorSpeedMps * elapsed * cos(rad)) / 110574.0
            targetLng = anchorLng + (anchorSpeedMps * elapsed * sin(rad)) / (111320.0 * cosLat)
        } else {
            targetLat = anchorLat; targetLng = anchorLng
        }

        val posAlpha = 1.0 - exp(-dt / 0.12)
        curLat += (targetLat - curLat) * posAlpha
        curLng += (targetLng - curLng) * posAlpha

        // 二阶临界阻尼航向平滑（无过冲、无抖动）
        val omega = 7.5f
        val dBrg = shortestDelta(curBearing, anchorBearing)
        val acc = omega * omega * dBrg - 2f * omega * bearingVel
        bearingVel += acc * dt.toFloat()
        curBearing = (curBearing + bearingVel * dt.toFloat() + 360f) % 360f

        val tgtZoom = if (anchorSpeedMps * 3.6 > 65.0) 16.9f else 17.6f
        curZoom += (tgtZoom - curZoom) * (1.0 - exp(-dt / 0.45)).toFloat()

        gm.moveCamera(
            CameraUpdateFactory.newCameraPosition(
                CameraPosition.Builder()
                    .target(LatLng(curLat, curLng))
                    .zoom(curZoom)
                    .tilt(if (isSatelliteMode) 46f else 52f)
                    .bearing(curBearing)
                    .build()
            )
        )
    }

    // v47 会话代际 + 到达停留 token
    @Volatile private var sessionGen = 0
    private val encodeLock = Any()
    private var arrivalStopRunnable: Runnable? = null

    fun start(context: Context, route: WebMotorRoute) {
        arrivalStopRunnable?.let { mainHandler.removeCallbacks(it) }
        arrivalStopRunnable = null
        sessionGen++
        if (running) stop()
        sessionGen++
        if (!GoogleCaptureHost.hasManifestKey(context)) return
        running = true
        poseInit = false
        curNight = null
        curThemeKey = null
        isSatelliteMode = false
        streamSide = 466
        buildRouteCum(route.points.map { LatLng(it[0], it[1]) })
        val appCtx = context.applicationContext
        appContextRef = appCtx
        Wifi3DPalette.load(appCtx)

        WifiStreamLink.onPanelSide = { side -> mainHandler.post { streamSide = side } }
        WifiStreamLink.start(appCtx)

        val gen = sessionGen
        mainHandler.post {
            if (!running || gen != sessionGen) return@post
            try {
                val thread = HandlerThread("motonav-g3d-encode").apply { start() }
                encodeThread = thread
                encodeHandler = Handler(thread.looper)

                val imgReader = ImageReader.newInstance(SIDE, SIDE, PixelFormat.RGBA_8888, 3)
                imgReader.setOnImageAvailableListener({ r -> onImageReady(r) }, encodeHandler)
                reader = imgReader

                val dm = appCtx.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
                val vd = dm.createVirtualDisplay(
                    "MotoNav-G3D-466", SIDE, SIDE, 240, imgReader.surface,
                    DisplayManager.VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY or
                        DisplayManager.VIRTUAL_DISPLAY_FLAG_PRESENTATION
                ) ?: error("VirtualDisplay failed")
                virtualDisplay = vd

                val pres = Presentation(appCtx, vd.display).apply {
                    window?.addFlags(
                        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                            WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
                    )
                    val root = FrameLayout(this.context).apply { clipChildren = true }
                    val mv = MapView(this.context)
                    mv.onCreate(null)
                    root.addView(mv, FrameLayout.LayoutParams(SIDE, MAP_VIEW_H))

                    val hud = RoundHudOverlayView(this.context)
                    root.addView(hud, FrameLayout.LayoutParams(SIDE, SIDE))
                    setContentView(root)
                    show()
                    window?.setLayout(SIDE, SIDE)

                    mapView = mv
                    hudView = hud
                    mv.onResume()
                    mv.getMapAsync { gm ->
                        // v47：迟到回调校验会话与 MapView 身份，不保留已销毁地图
                        if (gen != sessionGen || mapView !== mv || !running) return@getMapAsync
                        googleMap = gm
                        gm.mapType = GoogleMap.MAP_TYPE_NORMAL
                        gm.isBuildingsEnabled = true
                        gm.isTrafficEnabled = true
                        gm.isIndoorEnabled = false
                        gm.isMyLocationEnabled = false
                        gm.uiSettings.setAllGesturesEnabled(false)
                        applyTheme(gm, MapFeeder.nightNow)
                        if (routeLatLngs.isNotEmpty()) {
                            pastPoly = gm.addPolyline(
                                PolylineOptions().color(Color.parseColor("#6E7A8D")).width(8f).zIndex(2f)
                            )
                            aheadPoly = gm.addPolyline(
                                PolylineOptions().addAll(routeLatLngs).color(Color.parseColor("#4285F4")).width(11f).zIndex(3f)
                            )
                            gm.addMarker(MarkerOptions().position(routeLatLngs.last()))
                            gm.moveCamera(CameraUpdateFactory.newCameraPosition(
                                CameraPosition.Builder().target(routeLatLngs.first()).zoom(17.6f).tilt(52f).bearing(0f).build()
                            ))
                        }
                    }
                }
                presentation = pres
                mainHandler.removeCallbacks(cameraTicker)
                mainHandler.postDelayed(cameraTicker, CAMERA_TICK_MS)
                Wifi3DDebug.logEvent("G3D", "海外 Google 原生 3D Wi-Fi 推流已启动 (30Hz 平滑插值)")
            } catch (e: Throwable) {
                Wifi3DDebug.logEvent("G3D_ERR", "启动失败：${e.message}")
                stop()
            }
        }
    }

    fun refreshTheme() {
        if (!running) return
        mainHandler.post {
            val gm = googleMap ?: return@post
            applyTheme(gm, MapFeeder.nightNow)
        }
    }

    private fun applyTheme(gm: GoogleMap, isNight: Boolean) {
        val spec = Wifi3DPalette.specFor(isNight)
        val sat = (spec.mapType == com.amap.api.maps.AMap.MAP_TYPE_SATELLITE) || (MapFeeder.theme == MapFeeder.THEME_SAT)
        val key = "${if (isNight) 1 else 0}:${Wifi3DPalette.dayIndex}:${Wifi3DPalette.nightIndex}:${if (sat) 1 else 0}"
        if (curNight == isNight && curThemeKey == key) return
        curNight = isNight
        curThemeKey = key
        isSatelliteMode = sat
        gm.mapType = if (sat) GoogleMap.MAP_TYPE_SATELLITE else GoogleMap.MAP_TYPE_NORMAL
        gm.isBuildingsEnabled = !sat
        runCatching {
            gm.setMapStyle(if (!sat && isNight) MapStyleOptions(DARK_STYLE) else null)
        }
    }

    fun updateRoute(route: WebMotorRoute) {
        if (!running) return
        val pts = route.points.map { LatLng(it[0], it[1]) }
        mainHandler.post {
            buildRouteCum(pts)
            aheadPoly?.points = pts
            pastPoly?.points = emptyList()
        }
    }

    fun updateFrame(lat: Double, lng: Double, bearingDeg: Float, speedKmh: Int, hud: RoundHudOverlayView.HudState) {
        if (!running) return
        val now = SystemClock.elapsedRealtime()
        mainHandler.post {
            if (!running) return@post
            hudView?.update(hud)
            val gm = googleMap
            if (gm != null) applyTheme(gm, MapFeeder.nightNow)

            anchorLat = lat
            anchorLng = lng
            anchorBearing = bearingDeg
            anchorSpeedMps = speedKmh.coerceAtLeast(0) / 3.6
            anchorAtMs = now
            if (!poseInit) {
                curLat = lat
                curLng = lng
                curBearing = bearingDeg
                bearingVel = 0f
                curZoom = if (speedKmh > 65) 16.9f else 17.6f
                lastTickAtMs = now
                poseInit = true
            }
            if (routeTotalM > 10.0) {
                val (projM, distSq, nearIdx) = projectOnRoute(lat, lng)
                anchorRouteM = projM
                anchorOnRoute = distSq <= 28.0 * 28.0
                lastNearIdx = nearIdx
                // 仅在行驶推进 ≥18m 且非急转弯时更新折线，避免每帧重传整条折线拖垮 GL 帧率
                if (abs(bearingVel) <= 28f && abs(projM - lastPolyRedrawM) >= 18.0) {
                    lastPolyRedrawM = projM
                    pastPoly?.points = routeLatLngs.subList(0, nearIdx + 1)
                    val ahead = ArrayList<LatLng>(routeLatLngs.size - nearIdx + 1)
                    ahead.add(LatLng(lat, lng))
                    ahead.addAll(routeLatLngs.subList(nearIdx, routeLatLngs.size))
                    aheadPoly?.points = ahead
                }
            } else {
                anchorOnRoute = false
            }
        }
    }

    fun showArrival(summary: Wifi3DStreamHost.ArrivalSummary, holdMs: Long = 3500L) {
        if (!running) return
        val gen = sessionGen
        mainHandler.post { if (gen == sessionGen) hudView?.setArrivalSummary(summary) }
        arrivalStopRunnable?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable { if (gen == sessionGen) stop() }
        arrivalStopRunnable = r
        mainHandler.postDelayed(r, holdMs)
    }

    fun stop() {
        if (!running) return
        sessionGen++
        arrivalStopRunnable?.let { mainHandler.removeCallbacks(it) }
        arrivalStopRunnable = null
        running = false
        val ctx = appContextRef
        WifiStreamLink.onPanelSide = null
        WifiStreamLink.stop(sendExitCmd = true)
        if (ctx != null) BleLink.resumeAfterWifi3d(ctx, 2200L)
        mainHandler.post {
            mainHandler.removeCallbacks(cameraTicker)
            runCatching { mapView?.onPause() }
            runCatching { mapView?.onDestroy() }
            runCatching { presentation?.dismiss() }
            runCatching { virtualDisplay?.release() }
            runCatching { reader?.close() }
            runCatching { encodeThread?.quitSafely() }
            mapView = null; googleMap = null; presentation = null; virtualDisplay = null; reader = null
            encodeThread = null; encodeHandler = null; hudView = null; pastPoly = null; aheadPoly = null
            synchronized(encodeLock) {
                curBitmap?.recycle(); curBitmap = null
                streamBmp?.recycle(); streamBmp = null; streamCanvas = null
            }
            poseInit = false
        }
    }

    private fun onImageReady(reader: ImageReader) {
        val img = try { reader.acquireLatestImage() } catch (_: Exception) { null } ?: return
        synchronized(encodeLock) {
        try {
            val now = SystemClock.elapsedRealtime()
            if (!running || now - lastFrameAtMs < TARGET_FRAME_MS) return
            lastFrameAtMs = now
            val plane = img.planes[0]
            val buf = plane.buffer
            val pixelStride = plane.pixelStride
            val rowStride = plane.rowStride
            val rowPadding = rowStride - pixelStride * SIDE
            val bmpW = SIDE + rowPadding / pixelStride
            val bmp = curBitmap?.takeIf { !it.isRecycled && it.width == bmpW && it.height == SIDE }
                ?: Bitmap.createBitmap(bmpW, SIDE, Bitmap.Config.ARGB_8888).also { curBitmap = it }
            buf.rewind()
            bmp.copyPixelsFromBuffer(buf)

            val outSide = streamSide.coerceIn(240, SIDE)
            var outBmp = streamBmp
            if (outBmp == null || outBmp.isRecycled || outBmp.width != outSide || outBmp.height != outSide) {
                outBmp?.recycle()
                outBmp = Bitmap.createBitmap(outSide, outSide, Bitmap.Config.ARGB_8888)
                streamBmp = outBmp
                streamCanvas = Canvas(outBmp)
                dstStreamRect.set(0, 0, outSide, outSide)
            }
            streamCanvas?.drawBitmap(bmp, srcFullRect, dstStreamRect, if (outSide == SIDE) copyPaint else scalePaint)
            jpegOut.reset()
            val q = if (isSatelliteMode) 56 else JPEG_QUALITY
            outBmp.compress(Bitmap.CompressFormat.JPEG, q, jpegOut)
            // v47：超 64KB 帧自适应降质重编码，不再整帧丢弃冻屏
            if (jpegOut.size() > 60_000) {
                jpegOut.reset()
                outBmp.compress(Bitmap.CompressFormat.JPEG, 38, jpegOut)
                if (jpegOut.size() > 60_000) {
                    jpegOut.reset()
                    outBmp.compress(Bitmap.CompressFormat.JPEG, 26, jpegOut)
                }
            }
            WifiStreamLink.offerFrame(jpegOut.toByteArray())
        } catch (_: Throwable) {
        } finally {
            img.close()
        }
        }
    }
}
