package com.example.motonav

import android.app.Presentation
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.PixelFormat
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

/**
 * v43：海外 Google 原生 3D Wi-Fi 推屏宿主（466×466 @ ~20fps）。
 * - 完全复用现有 [VirtualDisplay] + [ImageReader] + [Presentation] + [RoundHudOverlayView] + [WifiStreamLink] 推流通道！
 * - 内部挂载原生 **Google Maps SDK for Android `MapView`**（`isBuildingsEnabled = true`, `isTrafficEnabled = true`, `tilt = 52f`, 车头朝上平滑跟随, 实时昼夜主题）。
 * - 零高德依赖、零固件改动，与国内 [Wifi3DStreamHost] 体验 100% 对齐！
 */
object GoogleWifi3DStreamHost {
    private const val SIDE = 466
    private const val MAP_VIEW_H = 546
    private const val TARGET_FRAME_MS = 45L
    private const val JPEG_QUALITY = 72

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
    private var appContextRef: Context? = null

    private var lastFrameAtMs = 0L
    private var lastCamAtMs = 0L
    private var curNight: Boolean? = null
    private var curThemeKey: String? = null
    @Volatile private var isSatelliteMode = false
    private var curBitmap: Bitmap? = null
    private var jpegOut = ByteArrayOutputStream(24 * 1024)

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

    fun start(context: Context, route: WebMotorRoute) {
        if (running) stop()
        if (!GoogleCaptureHost.hasManifestKey(context)) return
        running = true
        curNight = null
        curThemeKey = null
        isSatelliteMode = false
        streamSide = 466
        routeLatLngs = route.points.map { LatLng(it[0], it[1]) }
        val appCtx = context.applicationContext
        appContextRef = appCtx
        Wifi3DPalette.load(appCtx)

        WifiStreamLink.onPanelSide = { side -> mainHandler.post { streamSide = side } }
        WifiStreamLink.start(appCtx)

        mainHandler.post {
            if (!running) return@post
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
                Wifi3DDebug.logEvent("G3D", "海外 Google 原生 3D Wi-Fi 推流已启动")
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
        routeLatLngs = pts
        mainHandler.post {
            aheadPoly?.points = pts
            pastPoly?.points = emptyList()
        }
    }

    fun updateFrame(lat: Double, lng: Double, bearingDeg: Float, speedKmh: Int, hud: RoundHudOverlayView.HudState) {
        if (!running) return
        mainHandler.post {
            hudView?.update(hud)
            val gm = googleMap ?: return@post
            applyTheme(gm, MapFeeder.nightNow)
            val now = SystemClock.elapsedRealtime()
            if (now - lastCamAtMs >= 180L) {
                lastCamAtMs = now
                if (routeLatLngs.isNotEmpty()) {
                    var nearIdx = 0; var bestD = Double.MAX_VALUE
                    for (i in routeLatLngs.indices) {
                        val dl = routeLatLngs[i].latitude - lat
                        val dn = routeLatLngs[i].longitude - lng
                        val d = dl * dl + dn * dn
                        if (d < bestD) { bestD = d; nearIdx = i }
                    }
                    pastPoly?.points = routeLatLngs.subList(0, nearIdx + 1)
                    val ahead = ArrayList<LatLng>(routeLatLngs.size - nearIdx + 1)
                    ahead.add(LatLng(lat, lng))
                    ahead.addAll(routeLatLngs.subList(nearIdx, routeLatLngs.size))
                    aheadPoly?.points = ahead
                }
                val zoom = if (speedKmh > 60) 16.9f else 17.6f
                gm.animateCamera(CameraUpdateFactory.newCameraPosition(
                    CameraPosition.Builder().target(LatLng(lat, lng)).zoom(zoom).tilt(if (isSatelliteMode) 46f else 52f).bearing(bearingDeg).build()
                ), 220, null)
            }
        }
    }

    fun showArrival(summary: Wifi3DStreamHost.ArrivalSummary, holdMs: Long = 3500L) {
        if (!running) return
        mainHandler.post { hudView?.setArrivalSummary(summary) }
        mainHandler.postDelayed({ stop() }, holdMs)
    }

    fun stop() {
        if (!running) return
        running = false
        val ctx = appContextRef
        WifiStreamLink.onPanelSide = null
        WifiStreamLink.stop(sendExitCmd = true)
        if (ctx != null) BleLink.resumeAfterWifi3d(ctx, 2200L)
        mainHandler.post {
            runCatching { mapView?.onPause() }
            runCatching { mapView?.onDestroy() }
            runCatching { presentation?.dismiss() }
            runCatching { virtualDisplay?.release() }
            runCatching { reader?.close() }
            runCatching { encodeThread?.quitSafely() }
            mapView = null; googleMap = null; presentation = null; virtualDisplay = null; reader = null
            encodeThread = null; encodeHandler = null; hudView = null; pastPoly = null; aheadPoly = null
            curBitmap?.recycle(); curBitmap = null
        }
    }

    private fun onImageReady(reader: ImageReader) {
        val img = try { reader.acquireLatestImage() } catch (_: Exception) { null } ?: return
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
            val cropped = if (bmpW != SIDE) Bitmap.createBitmap(bmp, 0, 0, SIDE, SIDE) else bmp
            val outSide = streamSide.coerceIn(240, SIDE)
            val scaled = if (outSide != SIDE) Bitmap.createScaledBitmap(cropped, outSide, outSide, true) else cropped
            jpegOut.reset()
            scaled.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, jpegOut)
            WifiStreamLink.offerFrame(jpegOut.toByteArray())
            if (scaled !== cropped) scaled.recycle()
            if (cropped !== bmp) cropped.recycle()
        } catch (_: Throwable) {
        } finally {
            img.close()
        }
    }
}
