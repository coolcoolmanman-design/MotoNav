package com.example.motonav

import android.app.Presentation
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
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
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import com.amap.api.maps.AMap
import com.amap.api.maps.CameraUpdateFactory
import com.amap.api.maps.TextureMapView
import com.amap.api.maps.model.BitmapDescriptor
import com.amap.api.maps.model.BitmapDescriptorFactory
import com.amap.api.maps.model.CameraPosition
import com.amap.api.maps.model.CrossOverlay
import com.amap.api.maps.model.CrossOverlayOptions
import com.amap.api.maps.model.LatLng
import com.amap.api.maps.model.Marker
import com.amap.api.maps.model.MarkerOptions
import com.amap.api.maps.model.Polyline
import com.amap.api.maps.model.PolylineOptions
import com.autonavi.base.ae.gmap.gloverlay.AVectorCrossAttr
import android.graphics.Color
import android.graphics.Typeface
import java.io.ByteArrayOutputStream
import java.util.Calendar
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin

/**
 * Offscreen 466x466 3D AMap + Day/Night Marketing-Reference HUD renderer on VirtualDisplay.
 * Downscales cleanly to 320x320 Baseline JPEG (Q78, ~14 KB) -> ~22-26 fps zero-flicker on ESP32-S3!
 */
object Wifi3DStreamHost {
    data class TrafficSeg(
        val startM: Int,
        val endM: Int,
        val status: Int,
        val coords: List<LatLng> = emptyList()
    )
    data class MapCameraMarker(val lat: Double, val lng: Double, val speed: Int, val iconType: Int)
    data class ArrivalSummary(val meters: Int, val minutes: Int, val maxKmh: Int)

    private const val SIDE = 466
    @Volatile private var streamSide = 466   // v31：默认 466；收到固件 CAP,PANEL=360/320 后自动切换（双屏兼容）
    private const val MAP_VIEW_H = 546        // Hides bottom AMap watermark outside 466 circle
    private const val CAR_SCREEN_Y = 326
    private const val CAMERA_TICK_MS = 33L    // 30 Hz smooth camera interpolation
    private const val HUD_TICK_MS = 250L      // 4 Hz live HUD tick (keeps countdown ticking while parked!)
    private const val TARGET_FRAME_MS = 38L   // Avoids 60Hz vsync aliasing (50ms dropped to 66.7ms=15fps; 38ms -> steady ~20fps!)
    private const val JPEG_QUALITY = 70       // Crisp on 466px AMOLED, ~25% smaller JPEG -> faster ESP32-S3 decode

    private val mainHandler = Handler(Looper.getMainLooper())
    private var encodeThread: HandlerThread? = null
    private var encodeHandler: Handler? = null

    private var reader: ImageReader? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var presentation: Presentation? = null
    private var mapView: TextureMapView? = null
    private var aMap: AMap? = null
    private var appContextRef: Context? = null
    private var glCrossOverlay: CrossOverlay? = null
    private var crossResBmp: Bitmap? = null
    private var hudView: RoundHudOverlayView? = null
    private var routeOutline: Polyline? = null
    private val routeLines = ArrayList<Polyline>()
    private var pendingRoutePoints: List<LatLng>? = null
    private var routeCumM: DoubleArray = DoubleArray(0)
    private var routeTotalM: Double = 0.0
    private var trafficSegs: List<TrafficSeg> = emptyList()
    private var trafficTotalM: Int = 0
    private var lastTraveledRedrawM: Double = -100.0
    private var curTraveledM: Double = 0.0
    private val mapMarkers = ArrayList<Marker>()
    private var pendingDest: LatLng? = null
    private var pendingVias: List<LatLng> = emptyList()
    private var pendingCams: List<MapCameraMarker> = emptyList()
    private var destIconCache: BitmapDescriptor? = null
    private var viaIconCache: BitmapDescriptor? = null
    private val camIconCache = HashMap<String, BitmapDescriptor>()
    private var arrivalHoldPending = false
    // v47 会话代际：到达停留/迟到 post 带 token，新会话 start 时取消旧停留，旧定时器不能杀新推流
    @Volatile private var sessionGen = 0
    private val encodeLock = Any()
    private val arrivalStopRunnable = Runnable {
        arrivalHoldPending = false
        stopNow()
    }
    private var curNightMode: Boolean? = null
    private var curThemeKey: String? = null
    @Volatile private var isSatelliteMode = false
    @Volatile private var adaptiveSatJpegQ = 52

    private var poseInit = false
    private var curLat = 0.0
    private var curLng = 0.0
    private var curBearing = 0f
    private var bearingVel = 0f               // v30: 2nd-order critically-damped angular velocity (deg/s)
    private var curZoom = 17.5f
    private var anchorLat = 0.0
    private var anchorLng = 0.0
    private var anchorBearing = 0f
    private var anchorSpeedMps = 0.0
    private var anchorAtMs = 0L
    private var anchorOnRoute = false         // v30: true when GPS projects within 25m of planned route
    private var anchorRouteM = 0.0            // v30: projected meter position along route for curve sliding
    private var lastTickAtMs = 0L

    private var reusableRowBuf: Bitmap? = null
    private var streamBmp: Bitmap? = null
    private var streamCanvas: Canvas? = null
    private val copyPaint = Paint()           // 1:1 466x466 crop needs no bilinear filter overhead
    private val scalePaint = Paint(Paint.FILTER_BITMAP_FLAG) // 466->360/320 downscale uses bilinear filtering for crisp HUD text
    private val srcFullRect = Rect(0, 0, SIDE, SIDE)
    private val dstStreamRect = Rect(0, 0, SIDE, SIDE)
    private val jpegOut = ByteArrayOutputStream(24 * 1024)
    private var lastEncodeAt = 0L
    @Volatile private var running = false
    val isRunning: Boolean get() = running

    private val dayMapPaint = Paint().apply {
        colorFilter = ColorMatrixColorFilter(
            ColorMatrix(
                floatArrayOf(
                    0.94f, 0.00f, 0.00f, 0f, -4f,
                    0.00f, 1.06f, 0.02f, 0f,  4f,
                    0.00f, 0.05f, 1.15f, 0f, 12f,
                    0.00f, 0.00f, 0.00f, 1f,  0f
                )
            )
        )
    }
    private val nightMapPaint = Paint().apply {
        colorFilter = ColorMatrixColorFilter(
            ColorMatrix(
                floatArrayOf(
                    0.82f, 0.00f, 0.00f, 0f, -8f,
                    0.00f, 0.88f, 0.00f, 0f, -4f,
                    0.00f, 0.02f, 0.96f, 0f,  0f,
                    0.00f, 0.00f, 0.00f, 1f,  0f
                )
            )
        )
    }

    private val cameraTicker = object : Runnable {
        override fun run() {
            if (!running) return
            stepSmoothCamera()
            mainHandler.postDelayed(this, CAMERA_TICK_MS)
        }
    }

    private val hudTicker = object : Runnable {
        override fun run() {
            if (!running) return
            val night = isNightNow()
            applyDayNight(night)
            val fresh = NaviBridge.buildCurrentHudState()
            val effTotal = if (trafficTotalM > 0) trafficTotalM else routeTotalM.toInt()
            hudView?.update(fresh.copy(isNight = night, trafficSegs = trafficSegs, routeTotalM = effTotal))
            mainHandler.postDelayed(this, HUD_TICK_MS)
        }
    }

    private fun isNightNow(): Boolean = when (MapFeeder.nightMode) {
        MapFeeder.NIGHT_OFF -> false
        MapFeeder.NIGHT_ON -> true
        else -> {
            val h = Calendar.getInstance().get(Calendar.HOUR_OF_DAY)
            h >= 19 || h < 6
        }
    }

    /** Called when user changes day/night mode or 3D minimap palette in settings. */
    fun refreshTheme() {
        if (!running) return
        mainHandler.post {
            if (!running) return@post
            val night = isNightNow()
            curThemeKey = null
            applyDayNight(night)
            val fresh = NaviBridge.buildCurrentHudState()
            val effTotal = if (trafficTotalM > 0) trafficTotalM else routeTotalM.toInt()
            hudView?.update(fresh.copy(isNight = night, trafficSegs = trafficSegs, routeTotalM = effTotal))
        }
    }

    fun start(context: Context) {
        sessionGen++
        if (arrivalHoldPending) {
            // v47：到达总结停留期内开始新导航——取消旧停留，复用现有推流会话继续
            arrivalHoldPending = false
            mainHandler.removeCallbacks(arrivalStopRunnable)
            mainHandler.post { hudView?.setArrivalSummary(null) }
        }
        if (running) return
        running = true
        poseInit = false
        curNightMode = null
        curThemeKey = null
        val appCtx = context.applicationContext
        appContextRef = appCtx
        Wifi3DPalette.load(appCtx)
        AmapAutoTrafficReceiver.register(appCtx)
        streamSide = 466
        WifiStreamLink.onPanelSide = { side -> mainHandler.post { streamSide = side } }
        WifiStreamLink.start(appCtx)

        val gen = sessionGen
        mainHandler.post {
            if (!running || gen != sessionGen) return@post
            try {
                val thread = HandlerThread("motonav-3d-encode").apply { start() }
                encodeThread = thread
                encodeHandler = Handler(thread.looper)

                val imgReader = ImageReader.newInstance(SIDE, SIDE, PixelFormat.RGBA_8888, 3)
                imgReader.setOnImageAvailableListener({ r -> onImageReady(r) }, encodeHandler)
                reader = imgReader

                val dm = appCtx.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
                val vd = dm.createVirtualDisplay(
                    "MotoNav-3D-466", SIDE, SIDE, 240, imgReader.surface,
                    DisplayManager.VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY or
                        DisplayManager.VIRTUAL_DISPLAY_FLAG_PRESENTATION
                ) ?: error("VirtualDisplay creation failed")
                virtualDisplay = vd

                val pres = Presentation(appCtx, vd.display).apply {
                    window?.addFlags(
                        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                            WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
                    )
                    val root = FrameLayout(this.context).apply { clipChildren = true }
                    val mv = TextureMapView(this.context)
                    mv.onCreate(null)
                    root.addView(mv, FrameLayout.LayoutParams(SIDE, MAP_VIEW_H))

                    val hud = RoundHudOverlayView(this.context)
                    root.addView(hud, FrameLayout.LayoutParams(SIDE, SIDE))

                    setContentView(root)
                    show()
                    window?.setLayout(SIDE, SIDE)

                    mapView = mv
                    hudView = hud
                    val m = mv.map
                    aMap = m
                    m.uiSettings.setAllGesturesEnabled(false)
                    m.uiSettings.isZoomControlsEnabled = false
                    m.uiSettings.isCompassEnabled = false
                    m.uiSettings.isScaleControlsEnabled = false
                    m.uiSettings.setLogoBottomMargin(-200)
                    m.isMyLocationEnabled = false
                    m.isTrafficEnabled = false
                    m.showBuildings(true)
                    m.showIndoorMap(false)
                    m.showMapText(false)
                    applyDayNight(isNightNow())
                    m.setPointToCenter(SIDE / 2, CAR_SCREEN_Y)
                    m.setOnMapLoadedListener {
                        m.setPointToCenter(SIDE / 2, CAR_SCREEN_Y)
                        pendingRoutePoints?.let { drawRouteNow(m, it) }
                        redrawMarkersNow(m)
                    }
                    mv.onResume()
                }
                presentation = pres
                mainHandler.removeCallbacks(cameraTicker)
                mainHandler.removeCallbacks(hudTicker)
                mainHandler.postDelayed(cameraTicker, CAMERA_TICK_MS)
                mainHandler.postDelayed(hudTicker, HUD_TICK_MS)
            } catch (e: Throwable) {
                Wifi3DDebug.lastWifiEvent = "3D启动异常: ${e.javaClass.simpleName}: ${e.message}"
                Wifi3DDebug.logEvent("WIFI_ERR", Wifi3DDebug.lastWifiEvent)
                stop()
            }
        }
    }

    fun showArrivalSummary(summary: ArrivalSummary, holdMs: Long = 3500L) {
        if (!running) return
        arrivalHoldPending = true
        mainHandler.removeCallbacks(arrivalStopRunnable)
        mainHandler.post {
            hudView?.setArrivalSummary(summary)
        }
        mainHandler.postDelayed(arrivalStopRunnable, holdMs)
    }

    fun stop() {
        if (arrivalHoldPending) return
        stopNow()
    }

    private fun stopNow() {
        arrivalHoldPending = false
        mainHandler.removeCallbacks(arrivalStopRunnable)
        sessionGen++
        running = false
        val ctx = appContextRef
        WifiStreamLink.onPanelSide = null
        WifiStreamLink.stop(sendExitCmd = true)
        if (ctx != null) BleLink.resumeAfterWifi3d(ctx, 2200L)
        mainHandler.post {
            mainHandler.removeCallbacks(cameraTicker)
            mainHandler.removeCallbacks(hudTicker)
            try { glCrossOverlay?.remove() } catch (_: Exception) {}
            glCrossOverlay = null
            crossResBmp?.recycle(); crossResBmp = null
            clearRoutePolylines()
            clearMarkers()
            destIconCache = null; viaIconCache = null; camIconCache.clear()
            pendingDest = null; pendingVias = emptyList(); pendingCams = emptyList()
            trafficSegs = emptyList(); trafficTotalM = 0; routeCumM = DoubleArray(0); routeTotalM = 0.0
            curTraveledM = 0.0; lastTraveledRedrawM = -100.0
            try { mapView?.onPause() } catch (_: Exception) {}
            try { mapView?.onDestroy() } catch (_: Exception) {}
            mapView = null; aMap = null; hudView = null; appContextRef = null
            pendingRoutePoints = null
            try { presentation?.dismiss() } catch (_: Exception) {}
            presentation = null
            try { virtualDisplay?.release() } catch (_: Exception) {}
            virtualDisplay = null
            try { reader?.setOnImageAvailableListener(null, null); reader?.close() } catch (_: Exception) {}
            reader = null
            encodeThread?.quitSafely()
            encodeThread = null; encodeHandler = null
            synchronized(encodeLock) {
                reusableRowBuf?.recycle(); reusableRowBuf = null
                streamBmp?.recycle(); streamBmp = null; streamCanvas = null
            }
        }
    }

    private fun applyDayNight(night: Boolean) {
        val key = "${if (night) 1 else 0}:${Wifi3DPalette.dayIndex}:${Wifi3DPalette.nightIndex}"
        if (curNightMode == night && curThemeKey == key) return
        curNightMode = night
        curThemeKey = key
        val m = aMap
        val mv = mapView
        val spec = Wifi3DPalette.specFor(night)
        val sat = spec.mapType == AMap.MAP_TYPE_SATELLITE
        isSatelliteMode = sat
        if (sat) adaptiveSatJpegQ = 52
        m?.mapType = spec.mapType
        m?.showBuildings(!sat)
        mv?.setLayerType(View.LAYER_TYPE_HARDWARE, spec.makeMapPaint())
        pendingRoutePoints?.let { if (m != null) drawRouteNow(m, it) }
    }

    fun setCrossImage(bmp: Bitmap?) {
        if (!running) return
        val copy = if (bmp != null && !bmp.isRecycled) {
            try { bmp.copy(Bitmap.Config.ARGB_8888, false) } catch (_: Exception) { null }
        } else null
        val gen = sessionGen
        mainHandler.post {
            if (!running || gen != sessionGen) { copy?.recycle(); return@post }
            if (copy == null) {
                try { glCrossOverlay?.setVisible(false) } catch (_: Exception) {}
            }
            hudView?.setCrossImage(copy)
        }
    }

    /**
     * Renders regular city vector/model junction enlargements (showModeCross / AMapModelCross.getPicBuf1)
     * directly on TextureMapView's AMap via official CrossOverlay + AVectorCrossAttr at Rect(72, 92, 394, 266).
     */
    fun setModeCrossData(picBuf: ByteArray) {
        if (!running || picBuf.isEmpty()) return
        val dataCopy = picBuf.copyOf()
        mainHandler.post {
            val m = aMap
            if (m == null) {
                Wifi3DDebug.lastModeCrossDetail = "skip: aMap=null"
                return@post
            }
            try {
                val night = isNightNow()
                val attr = AVectorCrossAttr().apply {
                    stAreaRect = Rect(72, 92, 394, 266)
                    stAreaColor = if (night) Color.argb(235, 10, 26, 36) else Color.argb(230, 20, 54, 70)
                    fArrowBorderWidth = 22
                    stArrowBorderColor = Color.argb(255, 0, 50, 70)
                    fArrowLineWidth = 18
                    stArrowLineColor = Color.argb(255, 255, 208, 30)
                    dayMode = !night
                }
                val resBmp = crossResBmp?.takeIf { !it.isRecycled } ?: Bitmap.createBitmap(64, 64, Bitmap.Config.ARGB_8888).apply {
                    eraseColor(Color.WHITE)
                }.also { crossResBmp = it }
                val co = glCrossOverlay ?: m.addCrossOverlay(
                    CrossOverlayOptions().setAttribute(attr).setRes(resBmp)
                )?.also { created ->
                    glCrossOverlay = created
                    created.setImageMode(true)
                    created.setGenerateCrossImageListener { bmp, status ->
                        val info = "onGen bmp=${bmp?.width}x${bmp?.height} status=$status"
                        Wifi3DDebug.lastModeCrossDetail = info
                        Wifi3DDebug.logEvent("CROSS", info)
                        if (bmp != null && !bmp.isRecycled) {
                            setCrossImage(bmp)
                        }
                    }
                }
                if (co == null) {
                    Wifi3DDebug.lastModeCrossDetail = "addCrossOverlay 返回 null"
                    Wifi3DDebug.logEvent("CROSS_ERR", Wifi3DDebug.lastModeCrossDetail)
                    return@post
                }
                co.setAttribute(attr)
                co.setImageMode(true)
                val ret = co.setData(dataCopy)
                co.setVisible(true)
                Wifi3DDebug.lastModeCrossDetail = "CrossOverlay(imageMode=true).setData(${dataCopy.size}B) ret=$ret 等待onGen..."
                Wifi3DDebug.logEvent("CROSS", Wifi3DDebug.lastModeCrossDetail)
            } catch (e: Throwable) {
                Wifi3DDebug.lastModeCrossDetail = "CrossOverlay异常: ${e.javaClass.simpleName}: ${e.cause?.message ?: e.message}"
                Wifi3DDebug.logEvent("CROSS_ERR", Wifi3DDebug.lastModeCrossDetail)
            }
        }
    }

    fun updateNavFrame(
        lat: Double,
        lng: Double,
        bearingDeg: Float,
        speedKmh: Int,
        hud: RoundHudOverlayView.HudState
    ) {
        if (!running) return
        val gen = sessionGen
        val now = SystemClock.elapsedRealtime()
        val night = isNightNow()
        mainHandler.post {
            if (!running || gen != sessionGen) return@post
            applyDayNight(night)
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
                curZoom = targetZoom(speedKmh)
                lastTickAtMs = now
                poseInit = true
            }
            val totalM = routeTotalM
            if (totalM > 10.0) {
                val (projM, distSq) = resolveTraveledOfficialWithDist(lat, lng, hud.remainM)
                curTraveledM = projM
                anchorRouteM = projM
                anchorOnRoute = distSq <= 25.0 * 25.0
                // v34：已走灰线每 10m 实时刷灰，避免身后残留长段绿/黄线；仅急转弯(>28°/s)略微延后
                val turningNow = kotlin.math.abs(bearingVel) > 28f
                if (!turningNow && kotlin.math.abs(curTraveledM - lastTraveledRedrawM) >= 10.0) {
                    val m = aMap
                    val pts = pendingRoutePoints
                    if (m != null && pts != null) drawRouteNow(m, pts)
                }
            } else {
                anchorOnRoute = false
            }
            val effTotal = if (trafficTotalM > 0) trafficTotalM else routeTotalM.toInt()
            hudView?.update(hud.copy(isNight = night, trafficSegs = trafficSegs, routeTotalM = effTotal))
        }
    }

    /**
     * 结合高德官方剩余里程与当前车辆坐标在路线上的投影，精确定位已行驶分割点及垂距平方。
     */
    private fun resolveTraveledOfficialWithDist(lat: Double, lng: Double, remainM: Int): Pair<Double, Double> {
        val totalM = routeTotalM
        val expected = (totalM - remainM.toDouble()).coerceIn(0.0, totalM)
        val pts = pendingRoutePoints ?: return expected to Double.MAX_VALUE
        if (pts.size < 2 || routeCumM.size != pts.size || lat == 0.0) return expected to Double.MAX_VALUE

        val cosLat = cos(Math.toRadians(lat)).coerceAtLeast(0.2)
        var bestDistSq = Double.MAX_VALUE
        var bestOfficialM = expected
        for (i in 0 until pts.size - 1) {
            val m0 = routeCumM[i]
            val m1 = routeCumM[i + 1]
            if (kotlin.math.abs((m0 + m1) * 0.5 - expected) > 450.0) continue
            val a = pts[i]
            val b = pts[i + 1]
            val ax = (a.longitude - lng) * 111320.0 * cosLat
            val ay = (a.latitude - lat) * 110574.0
            val bx = (b.longitude - lng) * 111320.0 * cosLat
            val by = (b.latitude - lat) * 110574.0
            val vx = bx - ax
            val vy = by - ay
            val lenSq = vx * vx + vy * vy
            val t = if (lenSq > 0.01) ((-ax * vx - ay * vy) / lenSq).coerceIn(0.0, 1.0) else 0.0
            val px = ax + vx * t
            val py = ay + vy * t
            val dSq = px * px + py * py
            if (dSq < bestDistSq) {
                bestDistSq = dSq
                bestOfficialM = m0 + (m1 - m0) * t
            }
        }
        val resolved = if (bestDistSq <= 95.0 * 95.0) bestOfficialM.coerceIn(0.0, totalM) else expected
        return resolved to bestDistSq
    }

    fun updateRoute(
        points: List<LatLng>,
        officialCumM: DoubleArray? = null,
        vias: List<LatLng> = emptyList()
    ) {
        if (!running) return
        val cum: DoubleArray
        val total: Double
        if (officialCumM != null && officialCumM.size == points.size && officialCumM.isNotEmpty()) {
            cum = officialCumM
            total = officialCumM.last()
        } else {
            cum = DoubleArray(points.size)
            var acc = 0.0
            for (i in 1 until points.size) {
                val a = points[i - 1]
                val b = points[i]
                val cosLat = cos(Math.toRadians((a.latitude + b.latitude) * 0.5)).coerceAtLeast(0.2)
                val dx = (b.longitude - a.longitude) * 111320.0 * cosLat
                val dy = (b.latitude - a.latitude) * 110574.0
                acc += hypot(dx, dy)
                cum[i] = acc
            }
            total = acc
        }
        val gen = sessionGen
        mainHandler.post {
            if (!running || gen != sessionGen) return@post
            pendingRoutePoints = points
            routeCumM = cum
            routeTotalM = total
            curTraveledM = 0.0
            lastTraveledRedrawM = -100.0
            pendingDest = points.lastOrNull()
            pendingVias = vias
            val m = aMap ?: return@post
            drawRouteNow(m, points)
            redrawMarkersNow(m)
        }
    }

    fun updateTraffic(segs: List<TrafficSeg>, totalM: Int = 0) {
        if (!running) return
        val gen = sessionGen
        mainHandler.post {
            if (!running || gen != sessionGen) return@post
            trafficSegs = segs
            trafficTotalM = if (totalM > 0) totalM else (segs.maxOfOrNull { it.endM } ?: 0)
            val night = isNightNow()
            val fresh = NaviBridge.buildCurrentHudState()
            val effTotal = if (trafficTotalM > 0) trafficTotalM else routeTotalM.toInt()
            hudView?.update(fresh.copy(isNight = night, trafficSegs = trafficSegs, routeTotalM = effTotal))
            val m = aMap ?: return@post
            val pts = pendingRoutePoints ?: return@post
            drawRouteNow(m, pts)
        }
    }

    fun updateCameras(cams: List<MapCameraMarker>) {
        if (!running) return
        val gen = sessionGen
        mainHandler.post {
            if (!running || gen != sessionGen) return@post
            pendingCams = cams.take(8)
            val m = aMap ?: return@post
            redrawMarkersNow(m)
        }
    }

    /**
     * 对齐安卓高德地图导航五态路况配色：
     * 0=未知(高德蓝), 1=畅通(高德绿), 2=缓行(明黄), 3=拥堵(亮红), 4=严重拥堵(猪肝深红)
     */
    private fun trafficColor(status: Int, night: Boolean): Int = when (status) {
        4 -> 0xFF9E0B1C.toInt() // 严重拥堵（深紫红/猪肝红）
        3 -> 0xFFFF3333.toInt() // 拥堵（高德鲜红）
        2 -> 0xFFFFC400.toInt() // 缓行（高德明黄）
        0 -> 0xFF2B8EFF.toInt() // 未知路况（高德蓝）
        else -> if (night) 0xFF00E676.toInt() else 0xFF00C853.toInt() // 畅通（高德亮绿）
    }

    private fun statusAtMeter(mPos: Double): Int {
        val segs = trafficSegs
        if (segs.isEmpty()) return 1
        // 二分或顺序查找，mPos 已与官方 link.length / trafficTotalM 严格同尺度
        for (s in segs) {
            if (mPos >= s.startM && mPos <= s.endM) return s.status
        }
        return if (mPos < segs.first().startM) segs.first().status else segs.last().status
    }

    private fun clearRoutePolylines() {
        try { routeOutline?.remove() } catch (_: Exception) {}
        routeOutline = null
        for (pl in routeLines) {
            try { pl.remove() } catch (_: Exception) {}
        }
        routeLines.clear()
    }

    /**
     * v20：废弃会导致顶点颜色索引错位的高德单折线 colorValues(list)，
     * 改为按连续同色路段绘制独立单色 Polyline（相邻段共享衔接端点），彻底根治绿/黄/红乱跳错位。
     */
    private fun drawRouteNow(m: AMap, points: List<LatLng>) {
        clearRoutePolylines()
        if (points.size < 2) return
        val night = curNightMode == true
        val spec = Wifi3DPalette.specFor(night)
        lastTraveledRedrawM = curTraveledM
        val greyDone = if (night) 0xFF565E66.toInt() else 0xFF949CA4.toInt()
        val wScale = spec.routeWidthScale

        routeOutline = m.addPolyline(
            PolylineOptions().addAll(points).width(21f * wScale)
                .color(spec.routeOutlineColor).zIndex(10f)
        )

        val hasCum = routeCumM.size == points.size && routeTotalM > 1.0
        val scaleToTraffic = if (hasCum && trafficTotalM > 10) trafficTotalM.toDouble() / routeTotalM else 1.0

        var curColor = 0
        var hasRun = false
        val runPts = ArrayList<LatLng>()

        fun flushRun() {
            if (hasRun && runPts.size >= 2) {
                m.addPolyline(
                    PolylineOptions().addAll(runPts).width(14f * wScale).color(curColor).zIndex(11f)
                )?.let { routeLines.add(it) }
            }
            runPts.clear()
            hasRun = false
        }

        fun emitSeg(a: LatLng, b: LatLng, segCol: Int) {
            if (!hasRun) {
                curColor = segCol
                hasRun = true
                runPts.add(a)
                runPts.add(b)
            } else if (segCol == curColor) {
                runPts.add(b)
            } else {
                flushRun()
                curColor = segCol
                hasRun = true
                runPts.add(a)
                runPts.add(b)
            }
        }

        for (i in 0 until points.size - 1) {
            val pA = points[i]
            val pB = points[i + 1]
            if (!hasCum) {
                emitSeg(pA, pB, trafficColor(statusAtMeter(0.0), night))
                continue
            }
            val m0 = routeCumM[i]
            val m1 = routeCumM[i + 1]
            if (m1 <= curTraveledM) {
                emitSeg(pA, pB, greyDone)
            } else if (m0 < curTraveledM && m1 > curTraveledM && (m1 - m0) > 0.2) {
                // v34：在车辆当前位置精确切分折线段，车后立即变灰、车前紧接实时路况色
                val frac = ((curTraveledM - m0) / (m1 - m0)).coerceIn(0.0, 1.0)
                val splitPt = LatLng(
                    pA.latitude + (pB.latitude - pA.latitude) * frac,
                    pA.longitude + (pB.longitude - pA.longitude) * frac
                )
                emitSeg(pA, splitPt, greyDone)
                val aheadCol = trafficColor(statusAtMeter((curTraveledM + m1) * 0.5 * scaleToTraffic), night)
                emitSeg(splitPt, pB, aheadCol)
            } else {
                val midM = (m0 + m1) * 0.5
                emitSeg(pA, pB, trafficColor(statusAtMeter(midM * scaleToTraffic), night))
            }
        }
        flushRun()
    }

    private fun clearMarkers() {
        for (mk in mapMarkers) { try { mk.remove() } catch (_: Exception) {} }
        mapMarkers.clear()
    }

    private fun redrawMarkersNow(m: AMap) {
        clearMarkers()
        pendingDest?.let { d ->
            val icon = destIconCache ?: makeDestIcon().also { destIconCache = it }
            m.addMarker(MarkerOptions().position(d).icon(icon).anchor(0.5f, 0.85f).zIndex(15f))?.let { mapMarkers.add(it) }
        }
        if (pendingVias.isNotEmpty()) {
            val icon = viaIconCache ?: makeViaIcon().also { viaIconCache = it }
            for (v in pendingVias) {
                m.addMarker(MarkerOptions().position(v).icon(icon).anchor(0.5f, 0.5f).zIndex(14f))?.let { mapMarkers.add(it) }
            }
        }
        for (cam in pendingCams) {
            val key = "${cam.iconType}_${cam.speed}"
            val icon = camIconCache.getOrPut(key) { makeCamIcon(cam.speed, cam.iconType) }
            m.addMarker(MarkerOptions().position(LatLng(cam.lat, cam.lng)).icon(icon).anchor(0.5f, 0.5f).zIndex(13f))?.let { mapMarkers.add(it) }
        }
    }

    private fun makeDestIcon(): BitmapDescriptor {
        val bmp = Bitmap.createBitmap(44, 52, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        val p = Paint(Paint.ANTI_ALIAS_FLAG)
        p.color = 0xFFFF3B30.toInt()
        c.drawCircle(22f, 18f, 15f, p)
        p.style = Paint.Style.STROKE; p.strokeWidth = 3f; p.color = Color.WHITE
        c.drawCircle(22f, 18f, 15f, p)
        p.style = Paint.Style.FILL; p.color = Color.WHITE
        p.textSize = 18f; p.textAlign = Paint.Align.CENTER; p.typeface = Typeface.DEFAULT_BOLD
        c.drawText("终", 22f, 24f, p)
        p.color = 0xFFFF3B30.toInt()
        c.drawRect(20f, 33f, 24f, 48f, p)
        return BitmapDescriptorFactory.fromBitmap(bmp)
    }

    private fun makeViaIcon(): BitmapDescriptor {
        val bmp = Bitmap.createBitmap(30, 30, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        val p = Paint(Paint.ANTI_ALIAS_FLAG)
        p.color = 0xFFAF52DE.toInt()
        c.drawCircle(15f, 15f, 11f, p)
        p.style = Paint.Style.STROKE; p.strokeWidth = 2.5f; p.color = Color.WHITE
        c.drawCircle(15f, 15f, 11f, p)
        p.style = Paint.Style.FILL; p.color = Color.WHITE
        p.textSize = 13f; p.textAlign = Paint.Align.CENTER; p.typeface = Typeface.DEFAULT_BOLD
        c.drawText("经", 15f, 20f, p)
        return BitmapDescriptorFactory.fromBitmap(bmp)
    }

    private fun makeCamIcon(speed: Int, iconType: Int): BitmapDescriptor {
        val bmp = Bitmap.createBitmap(34, 34, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        val p = Paint(Paint.ANTI_ALIAS_FLAG)
        val isSpeed = speed > 0
        p.color = if (isSpeed) Color.WHITE else when (iconType) {
            2 -> 0xFFFF9500.toInt() // 拍照/违章
            else -> 0xFF0A84FF.toInt()
        }
        c.drawCircle(17f, 17f, 14f, p)
        p.style = Paint.Style.STROKE; p.strokeWidth = 3.2f
        p.color = if (isSpeed) 0xFFFF3B30.toInt() else Color.WHITE
        c.drawCircle(17f, 17f, 14f, p)
        p.style = Paint.Style.FILL
        p.color = if (isSpeed) 0xFF111111.toInt() else Color.WHITE
        p.textSize = if (isSpeed) 13f else 12f
        p.textAlign = Paint.Align.CENTER; p.typeface = Typeface.DEFAULT_BOLD
        c.drawText(if (isSpeed) speed.toString() else "拍", 17f, 22f, p)
        return BitmapDescriptorFactory.fromBitmap(bmp)
    }

    private fun targetZoom(speedKmh: Int): Float = when {
        speedKmh >= 95 -> 17.15f
        speedKmh >= 55 -> 17.45f
        else -> 17.85f
    }

    private fun shortestAngleDelta(target: Float, current: Float): Float {
        var d = (target - current) % 360f
        if (d > 180f) d -= 360f
        if (d < -180f) d += 360f
        return d
    }

    /** Binary-search sample of (lat, lng) along the planned route polyline at meter position `m`. */
    private fun sampleRouteAtMeter(m: Double): LatLng? {
        val pts = pendingRoutePoints ?: return null
        val cum = routeCumM
        if (pts.size < 2 || cum.size != pts.size) return null
        val clamped = m.coerceIn(0.0, cum.last())
        var lo = 0
        var hi = cum.size - 2
        while (lo <= hi) {
            val mid = (lo + hi) ushr 1
            when {
                clamped < cum[mid] -> hi = mid - 1
                clamped > cum[mid + 1] -> lo = mid + 1
                else -> {
                    val span = cum[mid + 1] - cum[mid]
                    val f = if (span > 1e-4) ((clamped - cum[mid]) / span).coerceIn(0.0, 1.0) else 0.0
                    val a = pts[mid]
                    val b = pts[mid + 1]
                    return LatLng(a.latitude + (b.latitude - a.latitude) * f, a.longitude + (b.longitude - a.longitude) * f)
                }
            }
        }
        return pts.last()
    }

    /** Computes smooth lookahead tangent bearing from `m` to `m + lookaheadM` along the route. */
    private fun bearingAlongRoute(m: Double, lookaheadM: Double): Float? {
        val a = sampleRouteAtMeter(m) ?: return null
        val b = sampleRouteAtMeter((m + lookaheadM).coerceAtMost(routeTotalM)) ?: return null
        val cosLat = cos(Math.toRadians(a.latitude)).coerceAtLeast(0.2)
        val dx = (b.longitude - a.longitude) * 111320.0 * cosLat
        val dy = (b.latitude - a.latitude) * 110574.0
        if (dx * dx + dy * dy < 4.0) return null
        return ((Math.toDegrees(kotlin.math.atan2(dx, dy)).toFloat()) + 360f) % 360f
    }

    private fun stepSmoothCamera() {
        val m = aMap ?: return
        if (!poseInit) return
        val now = SystemClock.elapsedRealtime()
        val dt = ((now - lastTickAtMs).coerceIn(10L, 120L)) / 1000.0
        val dtF = dt.toFloat()
        lastTickAtMs = now

        val ageS = ((now - anchorAtMs).coerceIn(0L, 1200L)) / 1000.0
        val predLat: Double
        val predLng: Double
        var targetBearing = anchorBearing

        // v30：车在规划路线上行驶时，沿路线折线滑行并用前方 14~26m 切线柔和预判转弯（彻底消除 1Hz 直线外推甩出弯道）
        val canSlideRoute = anchorOnRoute && anchorSpeedMps >= 1.2 && routeTotalM > 20.0
        val slidPt = if (canSlideRoute) {
            val predM = (anchorRouteM + anchorSpeedMps * ageS).coerceIn(0.0, routeTotalM)
            val lookM = (anchorSpeedMps * 1.4).coerceIn(14.0, 26.0)
            val tangent = bearingAlongRoute(predM, lookM)
            if (tangent != null) {
                val delta = shortestAngleDelta(tangent, anchorBearing)
                if (kotlin.math.abs(delta) < 60f) {
                    targetBearing = (anchorBearing + delta * 0.78f + 360f) % 360f
                }
            }
            sampleRouteAtMeter(predM)
        } else null

        if (slidPt != null) {
            predLat = slidPt.latitude
            predLng = slidPt.longitude
        } else {
            val rad = Math.toRadians(anchorBearing.toDouble())
            val distM = anchorSpeedMps * ageS
            val cosLat = cos(Math.toRadians(anchorLat)).coerceAtLeast(0.2)
            predLat = anchorLat + (distM * cos(rad)) / 111320.0
            predLng = anchorLng + (distM * sin(rad)) / (111320.0 * cosLat)
        }

        // Position smooth follow (hugs route cleanly without lateral twitch)
        val posAlpha = (1.0 - Math.exp(-dt / 0.18)).coerceIn(0.06, 0.45)
        curLat += (predLat - curLat) * posAlpha
        curLng += (predLng - curLng) * posAlpha

        // v30：航向角改用二阶临界阻尼弹簧（SmoothDamp，smoothTime=0.36s），角速度 C1 连续、无“甩一下顿一下”的步进感
        val omega = 2.0f / 0.36f
        val x = omega * dtF
        val exp = 1.0f / (1.0f + x + 0.48f * x * x + 0.235f * x * x * x)
        val change = -shortestAngleDelta(targetBearing, curBearing)
        val temp = (bearingVel + omega * change) * dtF
        bearingVel = ((bearingVel - omega * temp) * exp).coerceIn(-160f, 160f)
        curBearing = ((targetBearing + (change + temp) * exp) % 360f + 360f) % 360f

        val baseZ = targetZoom((anchorSpeedMps * 3.6).toInt())
        val tgtZ = if (NaviBridge.modeCrossActive) 18.35f else baseZ
        curZoom += (tgtZ - curZoom) * 0.08f

        m.setPointToCenter(SIDE / 2, CAR_SCREEN_Y)
        val cam = CameraPosition.Builder()
            .target(LatLng(curLat, curLng))
            .zoom(curZoom)
            .tilt(if (isSatelliteMode) 46f else 54f)
            .bearing(curBearing)
            .build()
        m.moveCamera(CameraUpdateFactory.newCameraPosition(cam))
    }

    private fun onImageReady(r: ImageReader) {
        val img = try { r.acquireLatestImage() } catch (_: Exception) { null } ?: return
        synchronized(encodeLock) {
        try {
            if (!running || !WifiStreamLink.connected) return
            val now = SystemClock.elapsedRealtime()
            if (now - lastEncodeAt < TARGET_FRAME_MS) return
            lastEncodeAt = now

            val plane = img.planes[0]
            val buf = plane.buffer
            val pixelStride = plane.pixelStride
            val rowStride = plane.rowStride
            val rowPadding = rowStride - pixelStride * SIDE
            val paddedW = SIDE + rowPadding / pixelStride

            val srcBmp = reusableRowBuf?.takeIf { it.width == paddedW && it.height == SIDE }
                ?: Bitmap.createBitmap(paddedW, SIDE, Bitmap.Config.ARGB_8888).also {
                    reusableRowBuf?.recycle()
                    reusableRowBuf = it
                }
            srcBmp.copyPixelsFromBuffer(buf)

            val side = streamSide
            val outBmp: Bitmap
            if (paddedW == SIDE && side == SIDE) {
                outBmp = srcBmp
            } else {
                val curOut = streamBmp
                if (curOut == null || curOut.width != side || curOut.height != side) {
                    curOut?.recycle()
                    val fresh = Bitmap.createBitmap(side, side, Bitmap.Config.ARGB_8888)
                    streamBmp = fresh
                    streamCanvas = Canvas(fresh)
                }
                outBmp = streamBmp!!
                val cv = streamCanvas ?: Canvas(outBmp).also { streamCanvas = it }
                dstStreamRect.set(0, 0, side, side)
                cv.drawBitmap(srcBmp, srcFullRect, dstStreamRect, if (side == SIDE) copyPaint else scalePaint)
            }

            jpegOut.reset()
            if (isSatelliteMode) {
                // v28 卫星模式动态控码率（保持 466×466 清晰度，稳控单帧在 22~34KB，彻底杜绝超 64KB 丢帧并提升 ESP32 解码帧率）
                var q = adaptiveSatJpegQ.coerceIn(36, 58)
                outBmp.compress(Bitmap.CompressFormat.JPEG, q, jpegOut)
                val sz1 = jpegOut.size()
                if (sz1 > 36_000) {
                    q = (q - 12).coerceAtLeast(32)
                    jpegOut.reset()
                    outBmp.compress(Bitmap.CompressFormat.JPEG, q, jpegOut)
                    if (jpegOut.size() > 60_000) {
                        jpegOut.reset()
                        outBmp.compress(Bitmap.CompressFormat.JPEG, 26, jpegOut)
                    }
                    adaptiveSatJpegQ = (adaptiveSatJpegQ - 4).coerceAtLeast(36)
                } else if (sz1 < 20_000 && adaptiveSatJpegQ < 58) {
                    adaptiveSatJpegQ += 2
                }
            } else {
                outBmp.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, jpegOut)
            }
            WifiStreamLink.offerFrame(jpegOut.toByteArray())
        } finally {
            img.close()
        }
        }
    }
}
