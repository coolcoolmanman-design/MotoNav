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
 * v38：100% 纯 Google 海外实路/模拟导航页（零高德 SDK / 零 AMap MapView）。
 * - 底图使用 Google Static Maps API 按车位自动更新（Web Mercator 精确投影路线与自车箭头）
 * - 支持三星 Fold 8 等阔折叠内屏展开（不锁竖屏、居中限宽卡片）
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
    private var pauseBtn: TextView? = null
    private var simSpeedBtn: TextView? = null

    private var lastTileLat = Double.NaN
    private var lastTileLng = Double.NaN
    private var tileLoading = false
    private var tileZoom = 16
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

        root = FrameLayout(this).apply { setBackgroundColor(S.BG) }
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
        turnCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = S.round(this@GoogleOverseasNavActivity, S.CARD, 22f, S.STROKE)
            elevation = S.dp(this@GoogleOverseasNavActivity, 10f)
            setPadding(dp(12), dp(12), dp(14), dp(10))
        }
        val row = LinearLayout(this).apply { gravity = Gravity.CENTER_VERTICAL }
        val arrowBox = FrameLayout(this).apply { background = S.gradient(this@GoogleOverseasNavActivity, 18f) }
        arrow = TurnArrowView(this)
        arrowBox.addView(arrow, FrameLayout.LayoutParams(-1, -1).apply { setMargins(dp(7), dp(7), dp(7), dp(7)) })
        row.addView(arrowBox, LinearLayout.LayoutParams(dp(68), dp(68)))
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(14), 0, 0, 0) }
        distText = label(36f, S.TEXT, bold = true).apply { typeface = S.NUM; isSingleLine = true }
        roadText = label(16f, S.TEXT).apply { maxLines = 2; ellipsize = TextUtils.TruncateAt.END }
        col.addView(distText); col.addView(roadText)
        row.addView(col, LinearLayout.LayoutParams(0, -2, 1f))
        turnCard.addView(row)
        statusText = label(11.5f, S.SUB).apply { isSingleLine = true; ellipsize = TextUtils.TruncateAt.END; setPadding(dp(2), dp(8), 0, 0) }
        turnCard.addView(statusText)
        root.addView(turnCard, FrameLayout.LayoutParams(-1, -2, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
    }

    private fun buildSpeedBadge() {
        val badge = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER
            background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(S.CARD); setStroke(dp(2), S.STROKE) }
            elevation = S.dp(this@GoogleOverseasNavActivity, 8f)
        }
        speedNum = label(24f, S.TEXT, bold = true).apply { typeface = S.NUM; gravity = Gravity.CENTER; text = "--" }
        badge.addView(speedNum)
        badge.addView(label(9f, S.SUB).apply { text = "km/h"; gravity = Gravity.CENTER })
        root.addView(badge, FrameLayout.LayoutParams(dp(64), dp(64), Gravity.START or Gravity.CENTER_VERTICAL).apply { leftMargin = dp(14) })
    }

    private fun buildBottomCard() {
        bottomCard = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            background = S.round(this@GoogleOverseasNavActivity, S.CARD, 22f, S.STROKE)
            elevation = S.dp(this@GoogleOverseasNavActivity, 10f)
            setPadding(dp(16), dp(12), dp(12), dp(12))
        }
        val info = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        remainText = label(20f, S.TEXT, bold = true).apply { typeface = S.NUM }
        etaText = label(12f, S.SUB)
        info.addView(remainText); info.addView(etaText)
        bottomCard.addView(info, LinearLayout.LayoutParams(0, -2, 1f))

        if (GoogleOverseasGuide.simulation) {
            pauseBtn = chipBtn("暂停", S.CARD_SOLID) {
                GoogleOverseasGuide.togglePause()
                pauseBtn?.text = if (GoogleOverseasGuide.paused) "继续" else "暂停"
            }
            bottomCard.addView(pauseBtn, LinearLayout.LayoutParams(-2, dp(40)).apply { rightMargin = dp(8) })
            simSpeedBtn = chipBtn("${GoogleOverseasGuide.simulationKmh}", S.CARD_SOLID) {
                GoogleOverseasGuide.cycleSimSpeed()
                simSpeedBtn?.text = "${GoogleOverseasGuide.simulationKmh}"
            }
            bottomCard.addView(simSpeedBtn, LinearLayout.LayoutParams(-2, dp(40)).apply { rightMargin = dp(8) })
        }
        bottomCard.addView(chipBtn("结束导航", S.PINK) {
            GoogleOverseasGuide.stop(true)
            finish()
        }.apply { setTextColor(Color.WHITE) }, LinearLayout.LayoutParams(-2, dp(40)))
        root.addView(bottomCard, FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL))
    }

    private fun chipBtn(t: String, bg: Int, onClick: () -> Unit) = TextView(this).apply {
        text = t; textSize = 13f; typeface = S.BOLD; setTextColor(S.TEXT); gravity = Gravity.CENTER
        setPadding(dp(14), 0, dp(14), 0)
        background = S.round(this@GoogleOverseasNavActivity, bg, 14f)
        setOnClickListener { onClick() }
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
            etaText.text = "预计 %02d:%02d 到达 · %d 分钟".format(cal.get(Calendar.HOUR_OF_DAY), cal.get(Calendar.MINUTE), (g.remainingS / 60).coerceAtLeast(1))

            if (!g.lat.isNaN() && !g.lng.isNaN()) {
                val moved = lastTileLat.isNaN() || abs(g.lat - lastTileLat) > 0.0022 || abs(g.lng - lastTileLng) > 0.0022
                if (moved && !tileLoading && Keys.hasGoogle(this@GoogleOverseasNavActivity)) {
                    val fLat = g.lat; val fLng = g.lng
                    tileLoading = true
                    worker.execute {
                        val bmp = GoogleOverseas.fetchStaticMapBitmap(this@GoogleOverseasNavActivity, fLat, fLng, tileZoom, 640, satellite = false)
                        main.post {
                            tileLoading = false
                            if (isFinishing || isDestroyed || bmp == null) return@post
                            tileBmp?.recycle(); tileBmp = bmp
                            lastTileLat = fLat; lastTileLng = fLng
                            mapCanvas.setTile(bmp, fLat, fLng, tileZoom)
                        }
                    }
                }
            }
            mapCanvas.invalidate()
            main.postDelayed(this, 300)
        }
    }

    private inner class LiveGoogleMapView : View(this) {
        private var bmp: Bitmap? = null
        private var cLat = 0.0
        private var cLng = 0.0
        private var zoom = 16
        private val routePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = S.CYAN; strokeWidth = dp(6).toFloat(); style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
        }
        private val routeOutline = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.parseColor("#0B2A38"); strokeWidth = dp(10).toFloat(); style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
        }
        private val arrowPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = S.PINK }
        private val arrowStroke = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; style = Paint.Style.STROKE; strokeWidth = dp(2).toFloat() }
        private val destPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor("#FF5A6A") }

        fun setTile(b: Bitmap, lat: Double, lng: Double, z: Int) {
            bmp = b; cLat = lat; cLng = lng; zoom = z; invalidate()
        }

        private fun mx(lng: Double, z: Int) = (lng + 180.0) / 360.0 * (256.0 * Math.pow(2.0, z.toDouble()))
        private fun my(lat: Double, z: Int): Double {
            val s = sin(Math.toRadians(lat.coerceIn(-85.0511, 85.0511)))
            return (0.5 - ln((1 + s) / (1 - s)) / (4 * Math.PI)) * (256.0 * Math.pow(2.0, z.toDouble()))
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            canvas.drawColor(Color.parseColor("#111019"))
            val w = width.toFloat(); val h = height.toFloat()
            val g = GoogleOverseasGuide
            val r = g.route ?: return
            val tile = bmp
            val refLat = if (tile != null) cLat else if (!g.lat.isNaN()) g.lat else r.points.first()[0]
            val refLng = if (tile != null) cLng else if (!g.lng.isNaN()) g.lng else r.points.first()[1]
            val scale = if (tile != null) maxOf(w, h) / tile.width.toDouble() else 1.4
            if (tile != null && !tile.isRecycled) {
                val side = maxOf(w, h)
                val left = (w - side) / 2f
                val top = (h - side) / 2f
                canvas.drawBitmap(tile, null, RectF(left, top, left + side, top + side), null)
            }
            val rmx = mx(refLng, zoom); val rmy = my(refLat, zoom)
            fun px(la: Double, lo: Double) = (w / 2.0 + (mx(lo, zoom) - rmx) * scale).toFloat()
            fun py(la: Double, lo: Double) = (h / 2.0 + (my(la, zoom) - rmy) * scale).toFloat()

            val pts = r.points
            if (pts.size >= 2) {
                val p = Path()
                p.moveTo(px(pts[0][0], pts[0][1]), py(pts[0][0], pts[0][1]))
                for (i in 1 until pts.size) p.lineTo(px(pts[i][0], pts[i][1]), py(pts[i][0], pts[i][1]))
                canvas.drawPath(p, routeOutline)
                canvas.drawPath(p, routePaint)
                val end = pts.last()
                canvas.drawCircle(px(end[0], end[1]), py(end[0], end[1]), dp(8).toFloat(), destPaint)
            }
            if (!g.lat.isNaN() && !g.lng.isNaN()) {
                val ax = px(g.lat, g.lng); val ay = py(g.lat, g.lng)
                canvas.save()
                canvas.translate(ax, ay)
                canvas.rotate(g.bearing)
                val tri = Path().apply {
                    moveTo(0f, -dp(16).toFloat())
                    lineTo(dp(11).toFloat(), dp(12).toFloat())
                    lineTo(0f, dp(6).toFloat())
                    lineTo(-dp(11).toFloat(), dp(12).toFloat())
                    close()
                }
                canvas.drawPath(tri, arrowPaint)
                canvas.drawPath(tri, arrowStroke)
                canvas.restore()
            }
        }
    }
}
