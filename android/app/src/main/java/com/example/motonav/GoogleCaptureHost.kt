package com.example.motonav

import android.app.Presentation
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.WindowManager
import android.widget.FrameLayout
import com.google.android.gms.maps.CameraUpdateFactory
import com.google.android.gms.maps.GoogleMap
import com.google.android.gms.maps.MapView
import com.google.android.gms.maps.model.CameraPosition
import com.google.android.gms.maps.model.LatLng
import com.google.android.gms.maps.model.LatLngBounds
import com.google.android.gms.maps.model.MapStyleOptions
import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.ln
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * v46：海外 BLE 导航原生 Google Maps SDK 离屏高清底图 + 3D 建筑物 M04 双快照（对齐国内 AmapCaptureHost 与 iOS GmsCaptureHost）：
 * 1) 2D 栅格底图 (`build`)：改用 `newLatLngBounds + projection.toScreenLocation + AmapSampleGrid.resample` 精确按米坐标重采样，
 *    彻底消除手机 DPI(2.5x~3x) 与 VirtualDisplay(160dpi) 不一致导致的 2~3 倍放大锯齿道路！
 * 2) 样式 16/17 (`captureM04`)：复用持久 530×530 Google MapView，仅隐藏标签（保留默认地形以启用 Google 原生 3D 建筑挤出），
 *    20° 俯仰 + 0.90m/px 投影标定 + 关楼/开楼双快照，输出标准 M04 `TYPE_MAPFC(14)` 3D 语义帧！
 */
object GoogleCaptureHost {
    private val main = Handler(Looper.getMainLooper())
    private const val SNAP_SIDE = 1440 // 留出边界余量，由 AmapSampleGrid 精确重采样到 1200×1200 @ 2m/px
    private const val M04_SIDE = 530
    private const val M04_TILT = 20.0f
    private val captureLock = Any()

    // 持久复用的 M04 530×530 离屏 MapView（避免每帧冷启动 MapView 耗时与配额浪费）
    private var m04Vd: VirtualDisplay? = null
    private var m04Reader: ImageReader? = null
    private var m04Pres: Presentation? = null
    private var m04Mv: MapView? = null
    private var m04Gm: GoogleMap? = null
    private var m04Serial = 0
    @Volatile private var m04HostGen = 0   // v47 host 代际，迟到 getMapAsync 不保留已销毁地图
    private var m04Pending: ((MapfcEncoder.M04Shot?, String?) -> Unit)? = null
    private var m04CachedZoom = 17.2f

    fun hasManifestKey(ctx: Context): Boolean = runCatching {
        val ai = ctx.packageManager.getApplicationInfo(ctx.packageName, PackageManager.GET_META_DATA)
        !ai.metaData?.getString("com.google.android.geo.API_KEY").isNullOrBlank()
    }.getOrDefault(false)

    private const val SEMANTIC_STYLE_JSON = """[
      {"elementType":"labels","stylers":[{"visibility":"off"}]},
      {"featureType":"poi","stylers":[{"visibility":"off"}]},
      {"featureType":"transit","stylers":[{"visibility":"off"}]},
      {"featureType":"landscape","elementType":"geometry","stylers":[{"color":"#dedede"}]},
      {"featureType":"landscape.natural","elementType":"geometry","stylers":[{"color":"#36c25b"}]},
      {"featureType":"poi.park","elementType":"geometry","stylers":[{"color":"#36c25b"}]},
      {"featureType":"water","elementType":"geometry","stylers":[{"color":"#2b7fff"}]},
      {"featureType":"road","elementType":"geometry","stylers":[{"color":"#ffffff"}]},
      {"featureType":"road","elementType":"geometry.stroke","stylers":[{"color":"#f8f8f8"}]}
    ]"""

    private const val MINIMAL_STYLE_JSON = """[
      {"elementType":"labels","stylers":[{"visibility":"off"}]},
      {"featureType":"poi","stylers":[{"visibility":"off"}]},
      {"featureType":"transit","stylers":[{"visibility":"off"}]},
      {"featureType":"landscape","elementType":"geometry","stylers":[{"color":"#101010"}]},
      {"featureType":"water","elementType":"geometry","stylers":[{"color":"#101010"}]},
      {"featureType":"road","elementType":"geometry","stylers":[{"color":"#ffffff"}]},
      {"featureType":"road","elementType":"geometry.stroke","stylers":[{"color":"#ffffff"}]}
    ]"""

    // 仅隐藏标签/POI/公交，不改 landscape.man_made 以 100% 保留 Google 原生 3D 建筑挤出
    private const val CLEAN_LABELS_OFF_JSON = """[
      {"elementType":"labels","stylers":[{"visibility":"off"}]},
      {"featureType":"poi","stylers":[{"visibility":"off"}]},
      {"featureType":"transit","stylers":[{"visibility":"off"}]}
    ]"""

    /** 释放持久 M04 离屏容器（离开样式 16/17 或结束导航时调用）。 */
    fun releaseM04Host() {
        m04HostGen++
        main.post {
            finishM04(null, "M04 渲染器已释放")
            runCatching { m04Mv?.onPause() }
            runCatching { m04Mv?.onDestroy() }
            runCatching { m04Pres?.dismiss() }
            runCatching { m04Vd?.release() }
            runCatching { m04Reader?.close() }
            m04Mv = null; m04Gm = null; m04Pres = null; m04Vd = null; m04Reader = null
        }
    }

    /** v46：海外样式 16/17 M04 3D 双截图（对齐 iOS GmsCaptureHost.captureM04）。必须在主线程调用。 */
    fun captureM04(
        ctx: Context,
        f: MapGeo.Frame,
        ax: Double,
        ay: Double,
        bearing: Double,
        targetMpp: Double = 0.90,
        centerForward: Double = 120.0,
        done: (MapfcEncoder.M04Shot?, String?) -> Unit
    ) {
        if (!hasManifestKey(ctx)) { done(null, "未配置 Google Maps API Key"); return }
        if (m04Pending != null) { done(null, "Google 正在取上一帧 M04"); return }
        m04Pending = done
        val id = ++m04Serial

        fun startWithMap(gm: GoogleMap) {
            if (id != m04Serial || m04Pending == null) return
            gm.mapType = GoogleMap.MAP_TYPE_NORMAL
            gm.isTrafficEnabled = false
            gm.isIndoorEnabled = false
            gm.isMyLocationEnabled = false
            gm.isBuildingsEnabled = false
            gm.uiSettings.setAllGesturesEnabled(false)
            runCatching { gm.setMapStyle(MapStyleOptions(CLEAN_LABELS_OFF_JSON)) }

            val rad = Math.toRadians(bearing)
            val cx = ax + sin(rad) * centerForward
            val cy = ay + cos(rad) * centerForward
            val centerLatLng = LatLng(f.lat(cy), f.lng(cx))
            val brg = ((bearing % 360.0 + 360.0) % 360.0).toFloat()

            fun screenPt(forward: Double, lateral: Double): android.graphics.Point {
                val north = forward * cos(rad) - lateral * sin(rad)
                val east = forward * sin(rad) + lateral * cos(rad)
                return gm.projection.toScreenLocation(LatLng(f.lat(ay + north), f.lng(ax + east)))
            }

            // v48：沉降与覆盖率验收（同步 iOS .223-.227）：
            // plain 拍前移相机后最小沉降 0.45s、with 沉降 0.65s（snapshot 回调只能顺延不能提前）；
            // 楼像素>=600 且上三分之一带>=60 接受，或像素>=600 且已重试>=2 接受；
            // 否则 0.5s 后只重拍 with（plain 复用、楼保持开），最多重试 3 次、总耗时 <11s，下发楼像素最多的一帧。
            val captureStartAt = SystemClock.elapsedRealtime()
            var lastCameraMoveAt = captureStartAt
            var bestWith: IntArray? = null
            var bestPixels = -1
            var bestTop = -1

            fun finishWith(plain: IntArray, withPx: IntArray, au: Int, av: Int, mmX: Int, mmY: Int, zoom: Float) {
                finishM04(
                    MapfcEncoder.M04Shot(
                        plain = plain,
                        withBuildings = withPx,
                        width = M04_SIDE,
                        height = M04_SIDE,
                        au = au,
                        av = av,
                        mmX = mmX,
                        mmY = mmY,
                        bearing = bearing,
                        pitch = M04_TILT.toDouble(),
                        zoom = zoom.toDouble()
                    ),
                    null
                )
            }

            fun takeShot(plain: IntArray?, au: Int, av: Int, mmX: Int, mmY: Int, zoom: Float, bldRetries: Int) {
                if (id != m04Serial || m04Pending == null) return
                gm.snapshot { bmp ->
                    if (id != m04Serial || m04Pending == null) {
                        if (bmp != null && !bmp.isRecycled) bmp.recycle()
                        return@snapshot
                    }
                    try {
                        if (bmp == null) {
                            // 重拍 with 失败但已有 best：下发 best，不整帧丢弃
                            val bw = bestWith
                            if (plain != null && bw != null) finishWith(plain, bw, au, av, mmX, mmY, zoom)
                            else finishM04(null, "Google M04 截图为空")
                            return@snapshot
                        }
                        val px = IntArray(M04_SIDE * M04_SIDE)
                        if (bmp.width == M04_SIDE && bmp.height == M04_SIDE) {
                            bmp.getPixels(px, 0, M04_SIDE, 0, 0, M04_SIDE, M04_SIDE)
                        } else {
                            val sc = Bitmap.createScaledBitmap(bmp, M04_SIDE, M04_SIDE, true)
                            sc.getPixels(px, 0, M04_SIDE, 0, 0, M04_SIDE, M04_SIDE)
                            if (sc !== bmp) sc.recycle()
                        }
                        if (plain == null) {
                            gm.isBuildingsEnabled = true
                            main.postDelayed({ takeShot(px, au, av, mmX, mmY, zoom, 0) }, 650L)
                        } else {
                            // 零楼检查与编码同阈值（GOOGLE_PARAMS），不再用单独的 hard=5
                            val check = MapfcEncoder.buildingMask(plain, px, M04_SIDE, M04_SIDE, MapfcEncoder.GOOGLE_PARAMS)
                            val pixels = check?.pixels ?: 0
                            val top = check?.topPixels ?: 0
                            if (pixels > bestPixels || (pixels == bestPixels && top > bestTop)) {
                                bestWith = px; bestPixels = pixels; bestTop = top
                            }
                            val accepted = (pixels >= 600 && top >= 60) || (pixels >= 600 && bldRetries >= 2)
                            val elapsed = SystemClock.elapsedRealtime() - captureStartAt
                            if (!accepted && bldRetries < 3 && elapsed < 10_000L) {
                                main.postDelayed({ takeShot(plain, au, av, mmX, mmY, zoom, bldRetries + 1) }, 500L)
                                return@snapshot
                            }
                            finishWith(plain, bestWith ?: px, au, av, mmX, mmY, zoom)
                        }
                    } catch (e: Throwable) {
                        val bw = bestWith
                        if (plain != null && bw != null) finishWith(plain, bw, au, av, mmX, mmY, zoom)
                        else finishM04(null, e.message ?: "Google M04 截图异常")
                    } finally {
                        if (bmp != null && !bmp.isRecycled) bmp.recycle()
                    }
                }
            }

            fun calibrate(zoom: Float, calibTries: Int) {
                if (id != m04Serial || m04Pending == null) return
                val carPt = screenPt(0.0, 0.0)
                val right = screenPt(0.0, 50.0)
                val left = screenPt(0.0, -50.0)
                val fwd = screenPt(25.0, 0.0)
                val back = screenPt(-25.0, 0.0)
                val dxPx = hypot((right.x - left.x).toDouble(), (right.y - left.y).toDouble()).coerceAtLeast(1.0)
                val dyPx = hypot((fwd.x - back.x).toDouble(), (fwd.y - back.y).toDouble()).coerceAtLeast(1.0)
                val mmX = (100_000.0 / dxPx).roundToInt()
                val mmY = (50_000.0 / dyPx).roundToInt()
                val targetMm = targetMpp * 1000.0
                val err = mmX.toDouble() / targetMm
                if (abs(err - 1.0) > 0.03 && calibTries < 3) {
                    val nextZoom = (zoom + (ln(err) / ln(2.0)).toFloat()).coerceIn(14.5f, 19.5f)
                    m04CachedZoom = nextZoom
                    lastCameraMoveAt = SystemClock.elapsedRealtime()
                    gm.moveCamera(CameraUpdateFactory.newCameraPosition(
                        CameraPosition.Builder().target(centerLatLng).zoom(nextZoom).tilt(M04_TILT).bearing(brg).build()
                    ))
                    main.postDelayed({ calibrate(nextZoom, calibTries + 1) }, 260L)
                    return
                }
                if (mmX < (targetMm * 0.65).roundToInt() || mmX > (targetMm * 1.40).roundToInt()) {
                    finishM04(null, "Google M04 比例尺异常($mmX)")
                    return
                }
                m04CachedZoom = zoom
                val au = carPt.x.coerceIn(16, M04_SIDE - 16)
                val av = carPt.y.coerceIn(16, M04_SIDE - 16)
                // plain 拍前最小沉降 0.45s（自最后一次移相机起算）
                val settleLeft = 450L - (SystemClock.elapsedRealtime() - lastCameraMoveAt)
                if (settleLeft > 0) {
                    main.postDelayed({
                        if (id == m04Serial && m04Pending != null)
                            takeShot(null, au, av, mmX.coerceIn(100, 5000), mmY.coerceIn(100, 5000), zoom, 0)
                    }, settleLeft)
                } else {
                    takeShot(null, au, av, mmX.coerceIn(100, 5000), mmY.coerceIn(100, 5000), zoom, 0)
                }
            }

            val initZoom = m04CachedZoom
            lastCameraMoveAt = SystemClock.elapsedRealtime()
            gm.moveCamera(CameraUpdateFactory.newCameraPosition(
                CameraPosition.Builder().target(centerLatLng).zoom(initZoom).tilt(M04_TILT).bearing(brg).build()
            ))
            main.postDelayed({ calibrate(initZoom, 0) }, 320L)
            main.postDelayed({
                if (id == m04Serial && m04Pending != null) finishM04(null, "Google M04 双截图超时")
            }, 12_000L)
        }

        val existing = m04Gm
        if (existing != null) {
            startWithMap(existing)
            return
        }
        try {
            val appCtx = ctx.applicationContext
            val r = ImageReader.newInstance(M04_SIDE, M04_SIDE, android.graphics.PixelFormat.RGBA_8888, 2)
            m04Reader = r
            val dm = appCtx.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
            val vd = dm.createVirtualDisplay(
                "MotoNav-GoogleM04", M04_SIDE, M04_SIDE, 160, r.surface,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY or
                    DisplayManager.VIRTUAL_DISPLAY_FLAG_PRESENTATION
            )
            m04Vd = vd
            val display = vd?.display ?: run { finishM04(null, "Google M04 显示器创建失败"); return }
            val pres = Presentation(appCtx, display).apply {
                window?.addFlags(
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                        WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
                )
                val root = FrameLayout(this.context)
                val mv = MapView(this.context)
                m04Mv = mv
                mv.onCreate(null)
                root.addView(mv, FrameLayout.LayoutParams(M04_SIDE, M04_SIDE))
                setContentView(root)
                show()
                window?.setLayout(M04_SIDE, M04_SIDE)
                mv.onResume()
                val hostGen = m04HostGen
                mv.getMapAsync { gm ->
                    if (hostGen != m04HostGen || m04Mv !== mv) return@getMapAsync
                    m04Gm = gm
                    startWithMap(gm)
                }
            }
            m04Pres = pres
        } catch (e: Throwable) {
            finishM04(null, "Google M04 初始化失败：${e.message}")
        }
    }

    private fun finishM04(shot: MapfcEncoder.M04Shot?, reason: String?) {
        val done = m04Pending ?: return
        m04Pending = null
        m04Serial++
        runCatching { m04Gm?.isBuildingsEnabled = false }
        done(shot, reason)
    }

    /** 同步后台线程调用：返回精确按米坐标对齐的 1200×1200（或卫星 400×400）有效 `RasterPacket` 字节数组。 */
    fun build(
        ctx: Context,
        f: MapGeo.Frame,
        cx: Double,
        cy: Double,
        style: Int,
        includeBuildings: Boolean,
        halfMeters: Double = 1200.0
    ): ByteArray? {
        if (!hasManifestKey(ctx)) return null
        synchronized(captureLock) {
            val isSat = (style == 10)
            val snapSize = if (isSat) 480 else SNAP_SIDE
            val outN = if (isSat) 400 else 1200
            val mpp = if (isSat) 3.5 else 2.0
            val x0 = (cx - halfMeters).roundToInt()
            val y0 = (cy + halfMeters).roundToInt()
            val north = f.lat(y0.toDouble())
            val south = f.lat(y0 - outN * mpp)
            val west = f.lng(x0.toDouble())
            val east = f.lng(x0 + outN * mpp)
            val margin = if (isSat) 60.0 else 140.0
            val bounds = LatLngBounds(
                LatLng(f.lat(y0 - outN * mpp - margin), f.lng(x0 - margin)),
                LatLng(f.lat(y0 + margin), f.lng(x0 + outN * mpp + margin))
            )
            val wantDiff = includeBuildings && MapStylePolicy.usesBuildings(style) && !isSat && style != 0 && style != 5

            class CapResult(
                val plain: Bitmap,
                val bld: Bitmap?,
                val left: Double,
                val top: Double,
                val right: Double,
                val bottom: Double
            )
            val capRef = AtomicReference<CapResult?>()
            val latch = CountDownLatch(1)

            var vd: VirtualDisplay? = null
            var reader: ImageReader? = null
            var pres: Presentation? = null
            var mv: MapView? = null

            main.post {
                try {
                    val appCtx = ctx.applicationContext
                    reader = ImageReader.newInstance(snapSize, snapSize, android.graphics.PixelFormat.RGBA_8888, 2)
                    val dm = appCtx.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
                    vd = dm.createVirtualDisplay(
                        "MotoNav-GoogleCap", snapSize, snapSize, 160, reader!!.surface,
                        DisplayManager.VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY or
                            DisplayManager.VIRTUAL_DISPLAY_FLAG_PRESENTATION
                    )
                    val display = vd?.display ?: run { latch.countDown(); return@post }
                    pres = Presentation(appCtx, display).apply {
                        window?.addFlags(
                            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
                        )
                        val root = FrameLayout(this.context)
                        val mapView = MapView(this.context)
                        mv = mapView
                        mapView.onCreate(null)
                        root.addView(mapView, FrameLayout.LayoutParams(snapSize, snapSize))
                        setContentView(root)
                        show()
                        window?.setLayout(snapSize, snapSize)
                        mapView.onResume()
                        mapView.getMapAsync { gm ->
                            gm.mapType = if (isSat) GoogleMap.MAP_TYPE_SATELLITE else GoogleMap.MAP_TYPE_NORMAL
                            gm.isTrafficEnabled = false
                            gm.isIndoorEnabled = false
                            gm.isMyLocationEnabled = false
                            gm.isBuildingsEnabled = false
                            gm.uiSettings.setAllGesturesEnabled(false)
                            if (!isSat) {
                                val styleJson = when (style) {
                                    0 -> CLEAN_LABELS_OFF_JSON
                                    5 -> MINIMAL_STYLE_JSON
                                    else -> SEMANTIC_STYLE_JSON
                                }
                                runCatching { gm.setMapStyle(MapStyleOptions(styleJson)) }
                            }
                            // v46：用 newLatLngBounds 精准对齐物理覆盖范围（自动适配任意手机 DPI），彻底告别 2~3x 放大锯齿！
                            gm.moveCamera(CameraUpdateFactory.newLatLngBounds(bounds, snapSize, snapSize, 0))
                            gm.setOnMapLoadedCallback {
                                // v48 plain 拍前最小沉降 0.45s
                                main.postDelayed({
                                    val proj = gm.projection
                                    val tl = proj.toScreenLocation(LatLng(north, west))
                                    val tr = proj.toScreenLocation(LatLng(north, east))
                                    val bl = proj.toScreenLocation(LatLng(south, west))
                                    gm.snapshot { snap1 ->
                                        if (snap1 == null) {
                                            latch.countDown()
                                            return@snapshot
                                        }
                                        val sx = snap1.width.toDouble() / snapSize.toDouble()
                                        val sy = snap1.height.toDouble() / snapSize.toDouble()
                                        val left = tl.x * sx
                                        val top = tl.y * sy
                                        val right = tr.x * sx
                                        val bottom = bl.y * sy
                                        if (!wantDiff) {
                                            capRef.set(CapResult(snap1, null, left, top, right, bottom))
                                            latch.countDown()
                                            return@snapshot
                                        }
                                        // v48 栅格双拍零楼检查+重试（M04 验收简化版）：
                                        // with 沉降 0.65s；步长 2 采样差分计数，楼像素>=150(≈600 全采样)
                                        // 且上带>=15(≈60) 接受，或像素>=150 且已重试>=2 接受；
                                        // 否则 0.5s 后只重拍 with（plain 复用、楼保持开），最多重试 2 次，保留 best。
                                        val plainPx = IntArray(snap1.width * snap1.height)
                                        snap1.getPixels(plainPx, 0, snap1.width, 0, 0, snap1.width, snap1.height)
                                        val buildStartAt = SystemClock.elapsedRealtime()
                                        var bestBld: Bitmap? = null
                                        var bestCount = -1
                                        var bestTop = -1
                                        fun diffCount(bmp: Bitmap): IntArray {
                                            if (bmp.width != snap1.width || bmp.height != snap1.height) return intArrayOf(0, 0)
                                            val px = IntArray(bmp.width * bmp.height)
                                            bmp.getPixels(px, 0, bmp.width, 0, 0, bmp.width, bmp.height)
                                            var cnt = 0; var topCnt = 0
                                            val topBand = bmp.height / 3
                                            var y = 0
                                            while (y < bmp.height) {
                                                val row = y * bmp.width
                                                var x = 0
                                                while (x < bmp.width) {
                                                    val a = plainPx[row + x]; val b = px[row + x]
                                                    val dr = abs(((a shr 16) and 0xFF) - ((b shr 16) and 0xFF))
                                                    val dg = abs(((a shr 8) and 0xFF) - ((b shr 8) and 0xFF))
                                                    val db = abs((a and 0xFF) - (b and 0xFF))
                                                    if (maxOf(dr, maxOf(dg, db)) >= 6) {
                                                        cnt++
                                                        if (y < topBand) topCnt++
                                                    }
                                                    x += 2
                                                }
                                                y += 2
                                            }
                                            return intArrayOf(cnt, topCnt)
                                        }
                                        fun takeWith(retries: Int) {
                                            gm.snapshot { snap2 ->
                                                if (snap2 == null) {
                                                    capRef.set(CapResult(snap1, bestBld, left, top, right, bottom))
                                                    latch.countDown()
                                                    return@snapshot
                                                }
                                                val (cnt, topCnt) = diffCount(snap2)
                                                if (cnt > bestCount || (cnt == bestCount && topCnt > bestTop)) {
                                                    if (bestBld != null && bestBld !== snap2) bestBld!!.recycle()
                                                    bestBld = snap2; bestCount = cnt; bestTop = topCnt
                                                } else {
                                                    snap2.recycle()
                                                }
                                                val accepted = (cnt >= 150 && topCnt >= 15) || (cnt >= 150 && retries >= 2)
                                                val elapsed = SystemClock.elapsedRealtime() - buildStartAt
                                                if (!accepted && retries < 2 && elapsed < 9_000L) {
                                                    main.postDelayed({ takeWith(retries + 1) }, 500L)
                                                    return@snapshot
                                                }
                                                capRef.set(CapResult(snap1, bestBld, left, top, right, bottom))
                                                latch.countDown()
                                            }
                                        }
                                        gm.isBuildingsEnabled = true
                                        main.postDelayed({ takeWith(0) }, 650L)
                                    }
                                }, 450L)
                            }
                        }
                    }
                } catch (_: Throwable) {
                    latch.countDown()
                }
            }

            try {
                latch.await(12, TimeUnit.SECONDS)
            } finally {
                main.post {
                    runCatching { mv?.onPause() }
                    runCatching { mv?.onDestroy() }
                    runCatching { pres?.dismiss() }
                    runCatching { vd?.release() }
                    runCatching { reader?.close() }
                }
            }

            val cap = capRef.get() ?: return null
            return try {
                val w = cap.plain.width
                val h = cap.plain.height
                val pRaw = IntArray(w * h)
                cap.plain.getPixels(pRaw, 0, w, 0, 0, w, h)
                val resampledPlain = try {
                    AmapSampleGrid.resample(pRaw, w, h, cap.left, cap.top, cap.right, cap.bottom, north, south, outN)
                } catch (_: Throwable) {
                    val sc = Bitmap.createScaledBitmap(cap.plain, outN, outN, true)
                    IntArray(outN * outN).also { sc.getPixels(it, 0, outN, 0, 0, outN, outN); if (sc !== cap.plain) sc.recycle() }
                }
                if (isSat) {
                    SatelliteRaster.encode(f, cx, cy, halfMeters, resampledPlain).bytes
                } else {
                    val resampledBld = if (wantDiff && cap.bld != null && cap.bld.width == w && cap.bld.height == h) {
                        val bRaw = IntArray(w * h)
                        cap.bld.getPixels(bRaw, 0, w, 0, 0, w, h)
                        try {
                            AmapSampleGrid.resample(bRaw, w, h, cap.left, cap.top, cap.right, cap.bottom, north, south, outN)
                        } catch (_: Throwable) { null }
                    } else null
                    encodePacket(resampledPlain, resampledBld, f.id, x0, y0, style)
                }
            } finally {
                cap.plain.recycle()
                cap.bld?.recycle()
            }
        }
    }

    private fun encodePacket(
        pPx: IntArray,
        bPx: IntArray?,
        frameId: Int,
        x0: Int,
        y0: Int,
        style: Int
    ): ByteArray? {
        val n = 1200
        if (pPx.size != n * n) return null

        val out = ByteArrayOutputStream(64 * 1024)
        fun writeU16(v: Int) { out.write(v and 0xFF); out.write((v ushr 8) and 0xFF) }
        fun writeI32(v: Int) { writeU16(v and 0xFFFF); writeU16((v ushr 16) and 0xFFFF) }

        writeU16(frameId)
        writeI32(x0)
        writeI32(y0)
        writeU16(n)
        writeU16(n)

        if (style == 0) {
            writeU16(2000 or 0x8000)
            val counts = HashMap<Int, Int>(256)
            var i = 0
            while (i < pPx.size) {
                val c = pPx[i]
                val rgb = (((c shr 19) and 31) shl 11) or (((c shr 10) and 63) shl 5) or ((c shr 3) and 31)
                counts[rgb] = (counts[rgb] ?: 0) + 1
                i += 5
            }
            val ranked = counts.entries.sortedByDescending { it.value }.map { it.key }.take(16).toMutableList()
            while (ranked.size < 16) ranked.add(ranked.lastOrNull() ?: 0)
            for (p in ranked) writeU16(p)
            val cache = HashMap<Int, Int>(256)
            fun idxOf(c: Int): Int {
                val rgb = (((c shr 19) and 31) shl 11) or (((c shr 10) and 63) shl 5) or ((c shr 3) and 31)
                cache[rgb]?.let { return it }
                val r = rgb shr 11; val g = (rgb shr 5) and 63; val b = rgb and 31
                var bestI = 0; var bestD = Int.MAX_VALUE
                for (k in 0 until 16) {
                    val p = ranked[k]
                    val dr = r - (p shr 11); val dg = g - ((p shr 5) and 63); val db = b - (p and 31)
                    val d = dr * dr * 4 + dg * dg + db * db * 4
                    if (d < bestD) { bestD = d; bestI = k }
                }
                cache[rgb] = bestI
                return bestI
            }
            writeRle(out, n) { x, y -> idxOf(pPx[y * n + x]) }
        } else {
            // v48 零楼不置建筑 flag：先数差分楼像素（与下方分类同阈值 dr+dg+db>=18）
            var bldDiffCount = 0
            if (bPx != null && bPx.size == n * n) {
                for (k in 0 until n * n) {
                    val c = pPx[k]; val c2 = bPx[k]
                    val dr = abs(((c shr 16) and 0xFF) - ((c2 shr 16) and 0xFF))
                    val dg = abs(((c shr 8) and 0xFF) - ((c2 shr 8) and 0xFF))
                    val db = abs((c and 0xFF) - (c2 and 0xFF))
                    if (dr + dg + db >= 18) bldDiffCount++
                }
            }
            val useBldFlag = (bPx != null && bPx.size == n * n && bldDiffCount > 0)
            writeU16(if (useBldFlag) (2000 or AmapBuildings.FLAG) else 2000)
            val baseIdx = ByteArray(n * n)
            for (k in 0 until n * n) {
                val c = pPx[k]
                val r = (c shr 16) and 0xFF; val g = (c shr 8) and 0xFF; val b = c and 0xFF
                baseIdx[k] = if (style == 5) {
                    if (r > 180 && g > 180 && b > 180) 1 else 0
                } else {
                    when {
                        b > r + 45 && b > g + 15 -> 3
                        g > r + 30 && g > b + 20 -> 2
                        r > 235 && g > 235 && b > 235 -> 1
                        else -> 0
                    }
                }.toByte()
            }
            val clean = MapGeo.dilateRoads(MapGeo.cleanRaster(baseIdx, n, n, minRoad = 25, minArea = 25), n, n)
            writeRle(out, n) { x, y ->
                val idx = y * n + x
                val cls = clean[idx].toInt() and 3
                if (useBldFlag && cls == 0) {
                    val c = pPx[idx]; val c2 = bPx!![idx]
                    val dr = abs(((c shr 16) and 0xFF) - ((c2 shr 16) and 0xFF))
                    val dg = abs(((c shr 8) and 0xFF) - ((c2 shr 8) and 0xFF))
                    val db = abs((c and 0xFF) - (c2 and 0xFF))
                    if (dr + dg + db >= 18) 4 else 0
                } else cls
            }
        }
        val bytes = out.toByteArray()
        return if (RasterPacket.valid(bytes, frameId, x0, y0)) bytes else null
    }

    private fun writeRle(out: ByteArrayOutputStream, n: Int, classify: (Int, Int) -> Int) {
        var curCls = -1
        var run = 0
        fun flush() {
            var left = run
            while (left > 0) {
                if (left <= 15) {
                    out.write(((left - 1) shl 4) or (curCls and 0x0F))
                    left = 0
                } else {
                    val take = minOf(left, 271)
                    out.write(0xF0 or (curCls and 0x0F))
                    out.write(take - 16)
                    left -= take
                }
            }
            run = 0
        }
        for (y in 0 until n) {
            for (x in 0 until n) {
                val cls = classify(x, y)
                if (cls == curCls) run++ else { if (run > 0) flush(); curCls = cls; run = 1 }
            }
        }
        if (run > 0) flush()
    }
}
