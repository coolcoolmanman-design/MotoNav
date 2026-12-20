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
import android.view.WindowManager
import android.widget.FrameLayout
import com.google.android.gms.maps.CameraUpdateFactory
import com.google.android.gms.maps.GoogleMap
import com.google.android.gms.maps.MapView
import com.google.android.gms.maps.model.CameraPosition
import com.google.android.gms.maps.model.LatLng
import com.google.android.gms.maps.model.MapStyleOptions
import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.roundToInt

/**
 * v43：海外 BLE 导航原生 Google Maps SDK 离屏高清底图 + 3D 建筑物轮廓双快照差分（对齐国内 AmapCaptureHost 与 iOS 221 GmsCaptureHost）。
 * - 样式 0（原版）与 10（卫星图）：直接抓取高清 600px 原生快照并编码为 1200×1200 @ 2000mm/px 16 色 RGB565 调色板包；
 * - 样式 5（极简黑白）：2 类语义纯道路；
 * - 样式 1 / 14 / 15 / 16 / 17：先 isBuildingsEnabled=false 截 plain，再 isBuildingsEnabled=true 截 bld，
 *   像素级差分抠出 **Google 原生 3D 建筑轮廓**，直接写入标准 `AmapBuildings.FLAG` 包下发圆屏（零固件改动）。
 * - 需 Manifest 已注入 `GOOGLE_MAPS_API_KEY`；否则返回 null，由 MapFeeder 平滑回退 `GoogleOverseas.fetchStaticRasterPacket`。
 */
object GoogleCaptureHost {
    private val main = Handler(Looper.getMainLooper())
    private const val SNAP_SIDE = 1200 // v44：原生 1:1 1200×1200 截图，消除 600px 放大导致的锯齿马赛克
    private val captureLock = Any()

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

    private const val CLEAN_LABELS_OFF_JSON = """[
      {"elementType":"labels","stylers":[{"visibility":"off"}]},
      {"featureType":"poi","stylers":[{"visibility":"off"}]},
      {"featureType":"transit","stylers":[{"visibility":"off"}]}
    ]"""

    /** 同步后台线程调用：返回有效 `RasterPacket` 字节数组，失败或无 Key 返回 null。 */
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
            val cLat = f.lat(cy)
            val cLng = f.lng(cx)
            val cosLat = cos(Math.toRadians(cLat)).coerceAtLeast(0.05)
            val isSat = (style == 10)
            val snapSize = if (isSat) 400 else SNAP_SIDE
            val targetMpp = (halfMeters * 2.0) / snapSize.toDouble()
            val zoom = (ln(156543.03392 * cosLat / targetMpp) / ln(2.0)).toFloat().coerceIn(10f, 20f)
            val wantDiff = includeBuildings && MapStylePolicy.usesBuildings(style) && !isSat && style != 0 && style != 5

            val plainRef = AtomicReference<Bitmap?>()
            val bldRef = AtomicReference<Bitmap?>()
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
                            gm.moveCamera(CameraUpdateFactory.newCameraPosition(
                                CameraPosition.Builder().target(LatLng(cLat, cLng)).zoom(zoom).tilt(0f).bearing(0f).build()
                            ))
                            gm.setOnMapLoadedCallback {
                                main.postDelayed({
                                    gm.snapshot { snap1 ->
                                        plainRef.set(snap1)
                                        if (!wantDiff || snap1 == null) {
                                            latch.countDown()
                                            return@snapshot
                                        }
                                        // 第二帧：打开 3D 建筑做差分抠楼块轮廓
                                        gm.isBuildingsEnabled = true
                                        main.postDelayed({
                                            gm.snapshot { snap2 ->
                                                bldRef.set(snap2)
                                                latch.countDown()
                                            }
                                        }, 550L)
                                    }
                                }, 350L)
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

            val plain = plainRef.get() ?: return null
            val bld = bldRef.get()
            return try {
                if (isSat) {
                    // v45：海外卫星图走与国内完全相同的 SatelliteRaster K-Means 16 色聚类编码（400×400 @ 3.5m/px），彻底告别单色模糊一团
                    val scaled = if (plain.width != 400 || plain.height != 400) {
                        Bitmap.createScaledBitmap(plain, 400, 400, true)
                    } else plain
                    val raw = IntArray(400 * 400)
                    scaled.getPixels(raw, 0, 400, 0, 0, 400, 400)
                    if (scaled !== plain) scaled.recycle()
                    SatelliteRaster.encode(f, cx, cy, halfMeters, raw).bytes
                } else {
                    encodePacket(plain, bld, f.id, (cx - halfMeters).roundToInt(), (cy + halfMeters).roundToInt(), style, wantDiff && bld != null)
                }
            } finally {
                plain.recycle()
                bld?.recycle()
            }
        }
    }

    private fun encodePacket(
        plain: Bitmap,
        bld: Bitmap?,
        frameId: Int,
        x0: Int,
        y0: Int,
        style: Int,
        withBuildings: Boolean
    ): ByteArray? {
        val n = 1200
        val w = plain.width
        val h = plain.height
        val pPx = IntArray(w * h)
        plain.getPixels(pPx, 0, w, 0, 0, w, h)
        val bPx = if (withBuildings && bld != null && bld.width == w && bld.height == h) {
            IntArray(w * h).also { bld.getPixels(it, 0, w, 0, 0, w, h) }
        } else null

        val out = ByteArrayOutputStream(64 * 1024)
        fun writeU16(v: Int) { out.write(v and 0xFF); out.write((v ushr 8) and 0xFF) }
        fun writeI32(v: Int) { writeU16(v and 0xFFFF); writeU16((v ushr 16) and 0xFFFF) }

        writeU16(frameId)
        writeI32(x0)
        writeI32(y0)
        writeU16(n)
        writeU16(n)

        val isPalette = (style == 0 || style == 10)
        if (isPalette) {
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
            writeRle(out, n, w, h) { x, y -> idxOf(pPx[y * w + x]) }
        } else {
            val useBldFlag = (bPx != null)
            writeU16(if (useBldFlag) (2000 or AmapBuildings.FLAG) else 2000)
            // 先归类并做 3×3 多数投票去噪平滑，消除斜向道路锯齿
            val baseIdx = ByteArray(n * n)
            for (y in 0 until n) {
                val sy = (y * h / n).coerceIn(0, h - 1)
                for (x in 0 until n) {
                    val sx = (x * w / n).coerceIn(0, w - 1)
                    val c = pPx[sy * w + sx]
                    val r = (c shr 16) and 0xFF; val g = (c shr 8) and 0xFF; val b = c and 0xFF
                    baseIdx[y * n + x] = if (style == 5) {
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
            }
            val clean = MapGeo.cleanRaster(baseIdx, n, n, minRoad = 25, minArea = 25)
            writeRle(out, n, n, n) { x, y ->
                val cls = clean[y * n + x].toInt() and 3
                if (bPx != null && cls == 0) {
                    val sx = (x * w / n).coerceIn(0, w - 1)
                    val sy = (y * h / n).coerceIn(0, h - 1)
                    val idx = sy * w + sx
                    val c = pPx[idx]; val c2 = bPx[idx]
                    val dr = kotlin.math.abs(((c shr 16) and 0xFF) - ((c2 shr 16) and 0xFF))
                    val dg = kotlin.math.abs(((c shr 8) and 0xFF) - ((c2 shr 8) and 0xFF))
                    val db = kotlin.math.abs((c and 0xFF) - (c2 and 0xFF))
                    if (dr + dg + db >= 18) 4 else 0
                } else cls
            }
        }
        val bytes = out.toByteArray()
        return if (RasterPacket.valid(bytes, frameId, x0, y0)) bytes else null
    }

    private fun writeRle(out: ByteArrayOutputStream, n: Int, w: Int, h: Int, classify: (Int, Int) -> Int) {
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
            val sy = (y * h / n).coerceIn(0, h - 1)
            for (x in 0 until n) {
                val sx = (x * w / n).coerceIn(0, w - 1)
                val cls = classify(sx, sy)
                if (cls == curCls) run++ else { if (run > 0) flush(); curCls = cls; run = 1 }
            }
        }
        if (run > 0) flush()
    }
}
