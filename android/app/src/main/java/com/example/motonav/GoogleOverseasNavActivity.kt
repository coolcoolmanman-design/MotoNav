package com.example.motonav

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import androidx.activity.OnBackPressedCallback
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import java.util.Calendar
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.sin

/**
 * v40：100% 纯 Google 海外实路/模拟导航页（零高德 SDK）。
 * - 默认 **车头朝上跟随导航视角（zoom 18，自车锚定下方 68% 处）**，接近 Google Maps App 真机导航体验！
 * - 底部支持一键切换 **「全览 / 跟随」**（全览自动缩放拟合完整路线）。
 * - 已行驶路线灰化、前方路线高亮蓝带深色描边 + 呼吸蓝圈白色导航箭头。
 * - 支持三星 Fold 8 等阔折叠内屏展开（不锁竖屏、居中限宽卡片）。
 */
class GoogleOverseasNavActivity : AppCompatActivity() {
    private val S = NavStyle
    private fun dp(v: Int) = S.dpi(this, v)
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()

    private lateinit var root: FrameLayout
    private lateinit var mapCanvas: LiveGoogleMapView
    private lateinit var turnCard: LinearLayout
    private lateinit var arrow: TurnArrowView
    private lateinit var distText: TextView
    private lateinit var roadText: TextView
    private lateinit var statusText: TextView
    private lateinit var speedNum: TextView
    private lateinit var remainText: TextView
    private lateinit var etaText: TextView
    private lateinit var bottomCard: LinearLayout
    private lateinit var viewModeBtn: TextView
    private var pauseBtn: TextView? = null
    private var simSpeedBtn: TextView? = null

    private var followMode = true
    private var smoothBearing = 0f
    private var lastTileLat = Double.NaN
    private var lastTileLng = Double.NaN
    private var lastTileZoom = -1
    private var tileLoading = false
    private var tileBmp: Bitmap? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        supportActionBar?.hide()
        if (GoogleOverseasGuide.route == null) { finish(); return }

        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        WindowInsetsControllerCompat(window, window.decorView).apply {
            hide(WindowInsetsCompat.Type.statusBars())
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
        window.navigationBarColor = Color.TRANSPARENT

        root = FrameLayout(this).apply { setBackgroundColor(Color.parseColor("#0F131A")) }
        mapCanvas = LiveGoogleMapView()
        root.addView(mapCanvas, FrameLayout.LayoutParams(-1, -1))

        buildTurnCard()
        buildSpeedBadge()
        buildBottomCard()
        setContentView(root)

        ViewCompat.setOnApplyWindowInsetsListener(root) { _, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            (turnCard.layoutParams as FrameLayout.LayoutParams).apply {
                leftMargin = bars.left + dp(12); rightMargin = bars.right + dp(12); topMargin = bars.top + dp(10)
            }
            (bottomCard.layoutParams as FrameLayout.LayoutParams).apply {
                leftMargin = bars.left + dp(12); rightMargin = bars.right + dp(12); bottomMargin = bars.bottom + dp(10)
            }
            turnCard.requestLayout(); bottomCard.requestLayout()
            insets
        }
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() { finish() }
        })
        main.post(refresh)
    }

    override fun onDestroy() {
        main.removeCallbacks(refresh)
        worker.shutdownNow()
        tileBmp?.recycle(); tileBmp = null
        super.onDestroy()
    }

    private fun label(size: Float, color: Int = S.TEXT, bold: Boolean = false) = TextView(this).apply {
        textSize = size; setTextColor(color); includeFontPadding = false; typeface = if (bold) S.BOLD else S.MEDIUM
    }

    private fun buildTurnCard() {
        // 接近 Google Maps 导航风格的翠绿高对比转向横幅
        turnCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = S.round(this@GoogleOverseasNavActivity, Color.parseColor("#0B6E4F"), 20f, Color.parseColor("#1D8E6B"))
            elevation = S.dp(this@GoogleOverseasNavActivity, 10f)
            setPadding(dp(12), dp(12), dp(14), dp(10))
        }
        val row = LinearLayout(this).apply { gravity = Gravity.CENTER_VERTICAL }
        val arrowBox = FrameLayout(this).apply {
            background = S.round(this@GoogleOverseasNavActivity, Color.parseColor("#094E38"), 16f)
        }
        arrow = TurnArrowView(this)
        arrowBox.addView(arrow, FrameLayout.LayoutParams(-1, -1).apply { setMargins(dp(7), dp(7), dp(7), dp(7)) })
        row.addView(arrowBox, LinearLayout.LayoutParams(dp(64), dp(64)))
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(14), 0, 0, 0) }
        distText = label(34f, Color.WHITE, bold = true).apply { typeface = S.NUM; isSingleLine = true }
        roadText = label(16f, Color.parseColor("#E6FFF6")).apply { maxLines = 2; ellipsize = TextUtils.TruncateAt.END }
        col.addView(distText); col.addView(roadText)
        row.addView(col, LinearLayout.LayoutParams(0, -2, 1f))
        turnCard.addView(row)
        statusText = label(11.5f, Color.parseColor("#B6E8D7")).apply {
            isSingleLine = true; ellipsize = TextUtils.TruncateAt.END; setPadding(dp(2), dp(7), 0, 0)
        }
        turnCard.addView(statusText)
        root.addView(turnCard, FrameLayout.LayoutParams(-1, -2, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
    }

    private fun buildSpeedBadge() {
        val badge = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER
            background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(Color.parseColor("#E6141A24")); setStroke(dp(2.5f.toInt()), Color.parseColor("#3B82F6")) }
            elevation = S.dp(this@GoogleOverseasNavActivity, 8f)
        }
        speedNum = label(24f, Color.WHITE, bold = true).apply { typeface = S.NUM; gravity = Gravity.CENTER; text = "--" }
        badge.addView(speedNum)
        badge.addView(label(9f, Color.parseColor("#A5B4C8")).apply { text = "km/h"; gravity = Gravity.CENTER })
        root.addView(badge, FrameLayout.LayoutParams(dp(64), dp(64), Gravity.START or Gravity.BOTTOM).apply {
            leftMargin = dp(14); bottomMargin = dp(96)
        })
    }

    private fun buildBottomCard() {
        bottomCard = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            background = S.round(this@GoogleOverseasNavActivity, Color.parseColor("#F0141A24"), 22f, Color.parseColor("#2A3547"))
            elevation = S.dp(this@GoogleOverseasNavActivity, 10f)
            setPadding(dp(16), dp(12), dp(12), dp(12))
        }
        val info = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        remainText = label(20f, Color.WHITE, bold = true).apply { typeface = S.NUM }
        etaText = label(12f, Color.parseColor("#9BA8BD"))
        info.addView(remainText); info.addView(etaText)
        bottomCard.addView(info, LinearLayout.LayoutParams(0, -2, 1f))

        viewModeBtn = chipBtn("全览", Color.parseColor("#232F42")) {
            followMode = !followMode
            viewModeBtn.text = if (followMode) "全览" else "跟随"
            lastTileLat = Double.NaN // 立即触发对应视角缩放底图拉取
            mapCanvas.invalidate()
        }
        bottomCard.addView(viewModeBtn, LinearLayout.LayoutParams(-2, dp(40)).apply { rightMargin = dp(8) })

        if (GoogleOverseasGuide.simulation) {
            pauseBtn = chipBtn("暂停", Color.parseColor("#232F42")) {
                GoogleOverseasGuide.togglePause()
                pauseBtn?.text = if (GoogleOverseasGuide.paused) "继续" else "暂停"
            }
            bottomCard.addView(pauseBtn, LinearLayout.LayoutParams(-2, dp(40)).apply { rightMargin = dp(8) })
            simSpeedBtn = chipBtn("${GoogleOverseasGuide.simulationKmh}", Color.parseColor("#232F42")) {
                GoogleOverseasGuide.cycleSimSpeed()
                simSpeedBtn?.text = "${GoogleOverseasGuide.simulationKmh}"
            }
            bottomCard.addView(simSpeedBtn, LinearLayout.LayoutParams(-2, dp(40)).apply { rightMargin = dp(8) })
        }
        bottomCard.addView(chipBtn("结束", Color.parseColor("#D93025")) {
            GoogleOverseasGuide.stop(true)
            finish()
        }.apply { setTextColor(Color.WHITE) }, LinearLayout.LayoutParams(-2, dp(40)))
        root.addView(bottomCard, FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL))
    }

    private fun chipBtn(t: String, bg: Int, onClick: () -> Unit) = TextView(this).apply {
        text = t; textSize = 13f; typeface = S.BOLD; setTextColor(Color.WHITE); gravity = Gravity.CENTER
        setPadding(dp(12), 0, dp(12), 0)
        background = S.round(this@GoogleOverseasNavActivity, bg, 14f)
        setOnClickListener { onClick() }
    }

    private fun shortestAngleDelta(from: Float, to: Float): Float {
        var d = (to - from) % 360f
        if (d > 180f) d -= 360f
        if (d < -180f) d += 360f
        return d
    }

    private val refresh = object : Runnable {
        override fun run() {
            val g = GoogleOverseasGuide
            if (!g.active && !g.arrived) { finish(); return }
            arrow.dir = g.direction
            distText.text = if (g.turnMeters >= 1000) "%.1f 公里".format(g.turnMeters / 1000.0) else "${g.turnMeters} 米"
            roadText.text = g.instruction
            statusText.text = "${g.status} · 圆屏: ${BleLink.status}"
            speedNum.text = if (g.lat.isNaN()) "--" else "${g.speed}"
            remainText.text = if (g.remaining >= 1000) "%.1f km".format(g.remaining / 1000.0) else "${g.remaining} m"
            val cal = Calendar.getInstance().apply { add(Calendar.SECOND, g.remainingS) }
            etaText.text = "预计 %02d:%02d · %d 分钟".format(cal.get(Calendar.HOUR_OF_DAY), cal.get(Calendar.MINUTE), (g.remainingS / 60).coerceAtLeast(1))

            // 平滑航向角插值
            smoothBearing = (smoothBearing + shortestAngleDelta(smoothBearing, g.bearing) * 0.35f + 360f) % 360f

            // 根据跟随/全览决定瓦片缩放与中心
            val r = g.route
            if (r != null && Keys.hasGoogle(this@GoogleOverseasNavActivity)) {
                val targetLat: Double
                val targetLng: Double
                val targetZoom: Int
                val threshold: Double
                if (followMode && !g.lat.isNaN() && !g.lng.isNaN()) {
                    // 车头前方约 140m 为中心拉取 zoom=18 超清导航底图，保证车头朝上旋转时整屏饱满
                    val rad = Math.toRadians(smoothBearing.toDouble())
                    val cosLat = cos(Math.toRadians(g.lat)).coerceAtLeast(0.05)
                    targetLat = g.lat + (120.0 * cos(rad)) / 111320.0
                    targetLng = g.lng + (120.0 * sin(rad)) / (111320.0 * cosLat)
                    targetZoom = 17
                    threshold = 0.0020
                } else {
                    var minLat = 90.0; var maxLat = -90.0; var minLng = 180.0; var maxLng = -180.0
                    for (p in r.points) {
                        if (p[0] < minLat) minLat = p[0]; if (p[0] > maxLat) maxLat = p[0]
                        if (p[1] < minLng) minLng = p[1]; if (p[1] > maxLng) maxLng = p[1]
                    }
                    targetLat = (minLat + maxLat) / 2.0
                    targetLng = (minLng + maxLng) / 2.0
                    val spanM = maxOf(abs(maxLat - minLat) * 111000.0, abs(maxLng - minLng) * 111000.0 * cos(Math.toRadians(targetLat))) * 1.35
                    targetZoom = GoogleOverseas.zoomForMeters(targetLat, spanM, 640)
                    threshold = 999.0
                }
                val needFetch = lastTileLat.isNaN() || targetZoom != lastTileZoom ||
                    abs(targetLat - lastTileLat) > threshold || abs(targetLng - lastTileLng) > threshold
                if (needFetch && !tileLoading) {
                    tileLoading = true
                    worker.execute {
                        val bmp = GoogleOverseas.fetchStaticMapBitmap(this@GoogleOverseasNavActivity, targetLat, targetLng, targetZoom, 640, satellite = false)
                        main.post {
                            tileLoading = false
                            if (isFinishing || isDestroyed || bmp == null) return@post
                            tileBmp?.recycle(); tileBmp = bmp
                            lastTileLat = targetLat; lastTileLng = targetLng; lastTileZoom = targetZoom
                            mapCanvas.setTile(bmp, targetLat, targetLng, targetZoom)
                        }
                    }
                }
            }
            mapCanvas.invalidate()
            main.postDelayed(this, 100)
        }
    }

    private inner class LiveGoogleMapView : View(this) {
        private var bmp: Bitmap? = null
        private var tLat = 0.0
        private var tLng = 0.0
        private var tZoom = 17

        private val gridPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor("#1A2230"); strokeWidth = dp(1).toFloat() }
        private val traveledPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.parseColor("#5C6B82"); strokeWidth = dp(8).toFloat(); style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
        }
        private val routeOutline = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.parseColor("#174EA6"); strokeWidth = dp(14).toFloat(); style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
        }
        private val routePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.parseColor("#4285F4"); strokeWidth = dp(9).toFloat(); style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
        }
        private val haloPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor("#444285F4") }
        private val puckOuter = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
        private val puckInner = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor("#4285F4") }
        private val arrowWhite = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
        private val destPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor("#EA4335") }
        private val destRing = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; style = Paint.Style.STROKE; strokeWidth = dp(2).toFloat() }

        fun setTile(b: Bitmap, lat: Double, lng: Double, z: Int) {
            bmp = b; tLat = lat; tLng = lng; tZoom = z; invalidate()
        }

        private fun mx(lng: Double, z: Int) = (lng + 180.0) / 360.0 * (256.0 * Math.pow(2.0, z.toDouble()))
        private fun my(lat: Double, z: Int): Double {
            val s = sin(Math.toRadians(lat.coerceIn(-85.0511, 85.0511)))
            return (0.5 - ln((1 + s) / (1 - s)) / (4 * Math.PI)) * (256.0 * Math.pow(2.0, z.toDouble()))
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            canvas.drawColor(Color.parseColor("#111722"))
            val w = width.toFloat(); val h = height.toFloat()
            val g = GoogleOverseasGuide
            val r = g.route ?: return
            val pts = r.points
            if (pts.size < 2) return

            val carLat = if (!g.lat.isNaN()) g.lat else pts.first()[0]
            val carLng = if (!g.lng.isNaN()) g.lng else pts.first()[1]

            // 跟随模式：车头朝上 + 自车锁定下方 68% 处 + zoom 18 街道级
            // 全览模式：北朝上 + 拟合完整路线
            val viewZoom = if (followMode) 17.5 else tZoom.toDouble()
            val anchorLat = if (followMode) carLat else tLat
            val anchorLng = if (followMode) carLng else tLng
            val screenAnchorX = w / 2f
            val screenAnchorY = if (followMode) h * 0.68f else h * 0.50f
            val scaleFactor = if (followMode) {
                // 让 640px 瓦片放大到街道级饱满视野（旋转时覆盖四角）
                maxOf(w, h).toDouble() / 420.0
            } else {
                minOf(w, h).toDouble() / 640.0
            }

            // 查找最近路线点用于切分「已行驶灰线 / 前方蓝线」
            var nearIdx = 0
            var bestD = Double.MAX_VALUE
            for (i in pts.indices) {
                val dl = pts[i][0] - carLat; val dn = pts[i][1] - carLng
                val d = dl * dl + dn * dn
                if (d < bestD) { bestD = d; nearIdx = i }
            }

            canvas.save()
            if (followMode) {
                canvas.translate(screenAnchorX, screenAnchorY)
                canvas.rotate(-smoothBearing)
                canvas.translate(-screenAnchorX, -screenAnchorY)
            }

            val zInt = tZoom
            val amx = mx(anchorLng, zInt); val amy = my(anchorLat, zInt)
            fun sx(la: Double, lo: Double) = (screenAnchorX + (mx(lo, zInt) - amx) * scaleFactor).toFloat()
            fun sy(la: Double, lo: Double) = (screenAnchorY + (my(la, zInt) - amy) * scaleFactor).toFloat()

            val tile = bmp
            if (tile != null && !tile.isRecycled) {
                val tCx = sx(tLat, tLng)
                val tCy = sy(tLat, tLng)
                val half = (tile.width * scaleFactor / 2.0).toFloat()
                canvas.drawBitmap(tile, null, RectF(tCx - half, tCy - half, tCx + half, tCy + half), null)
            } else {
                // 未填 Google Key 时绘制极简街道网格参考
                var gx = -w
                while (gx < w * 2) { canvas.drawLine(gx, -h, gx, h * 2, gridPaint); gx += dp(48) }
                var gy = -h
                while (gy < h * 2) { canvas.drawLine(-w, gy, w * 2, gy, gridPaint); gy += dp(48) }
            }

            // 已走路线（灰色）
            if (nearIdx > 0) {
                val past = Path()
                past.moveTo(sx(pts[0][0], pts[0][1]), sy(pts[0][0], pts[0][1]))
                for (i in 1..nearIdx) past.lineTo(sx(pts[i][0], pts[i][1]), sy(pts[i][0], pts[i][1]))
                canvas.drawPath(past, traveledPaint)
            }

            // 前方路线（Google 蓝 + 深蓝描边）
            val ahead = Path()
            ahead.moveTo(sx(carLat, carLng), sy(carLat, carLng))
            for (i in nearIdx until pts.size) ahead.lineTo(sx(pts[i][0], pts[i][1]), sy(pts[i][0], pts[i][1]))
            canvas.drawPath(ahead, routeOutline)
            canvas.drawPath(ahead, routePaint)

            // 终点红点
            val end = pts.last()
            val ex = sx(end[0], end[1]); val ey = sy(end[0], end[1])
            canvas.drawCircle(ex, ey, dp(9).toFloat(), destPaint)
            canvas.drawCircle(ex, ey, dp(9).toFloat(), destRing)

            canvas.restore()

            // 绘制自车蓝底白箭头导航标（跟随模式下永远居中偏下朝上）
            val cx = if (followMode) screenAnchorX else sx(carLat, carLng)
            val cy = if (followMode) screenAnchorY else sy(carLat, carLng)
            canvas.save()
            canvas.translate(cx, cy)
            if (!followMode) canvas.rotate(smoothBearing)
            canvas.drawCircle(0f, 0f, dp(26).toFloat(), haloPaint)
            canvas.drawCircle(0f, 0f, dp(17).toFloat(), puckOuter)
            canvas.drawCircle(0f, 0f, dp(14).toFloat(), puckInner)
            val tri = Path().apply {
                moveTo(0f, -dp(9).toFloat())
                lineTo(dp(7).toFloat(), dp(7).toFloat())
                lineTo(0f, dp(3).toFloat())
                lineTo(-dp(7).toFloat(), dp(7).toFloat())
                close()
            }
            canvas.drawPath(tri, arrowWhite)
            canvas.restore()
        }
    }
}
