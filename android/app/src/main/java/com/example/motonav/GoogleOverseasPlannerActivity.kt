package com.example.motonav

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.location.LocationManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import java.util.concurrent.Executors
import kotlin.math.abs

/**
 * v37：海外 Google 导航规划页（仅保留 Google 引擎，移植自 iOS 0.16.2.221）。
 * - 免 Google Play 服务依赖，纯 HTTPS 调用 Google Routes API v2 + Places/Geocoding + Static Maps（带 OSRM 兜底）。
 * - 自适应折叠屏/阔折叠大屏（不锁定竖屏，宽度>=600dp 自动左右分栏或居中限宽）。
 * - 规划完成后复用现有 [WebMotorGuide] + [MotorWebNavActivity]（WGS-84，驱动圆屏 BLE 导航与手机 HUD）。
 */
class GoogleOverseasPlannerActivity : AppCompatActivity() {
    private val S = NavStyle
    private fun dp(v: Int) = S.dpi(this, v)
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newFixedThreadPool(2)

    private lateinit var startText: TextView
    private lateinit var endText: TextView
    private lateinit var statusText: TextView
    private lateinit var previewView: RoutePreviewCanvas
    private lateinit var altRow: LinearLayout
    private lateinit var actionsRow: LinearLayout
    private lateinit var modeBtn: TextView

    private var startPt: MotorPoint? = null
    private var endPt: MotorPoint? = null
    private val viaPts = ArrayList<MotorPoint>()
    private lateinit var viasContainer: LinearLayout
    private var twoWheeler = false
    private var routes: List<WebMotorRoute> = emptyList()
    private var selectedIdx = -1
    private var lastSourceLabel = "Google"
    private var bgBitmap: Bitmap? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        supportActionBar?.hide()
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.statusBarColor = S.BG
        window.navigationBarColor = S.BG

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(S.BG)
        }
        ViewCompat.setOnApplyWindowInsetsListener(root) { v, ins ->
            val bars = ins.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            v.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            ins
        }

        // 顶部栏
        val topBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(8), dp(6), dp(12), dp(6))
        }
        topBar.addView(pillBtn("返回", S.CARD_SOLID) { finish() }, LinearLayout.LayoutParams(dp(64), dp(40)))
        topBar.addView(TextView(this).apply {
            text = "海外 Google 导航"
            textSize = 18f
            typeface = S.BOLD
            setTextColor(S.TEXT)
            setPadding(dp(12), 0, 0, 0)
        }, LinearLayout.LayoutParams(0, -2, 1f))
        modeBtn = pillBtn("驾车", S.CARD_SOLID) {
            twoWheeler = !twoWheeler
            modeBtn.text = if (twoWheeler) "摩托" else "驾车"
            if (startPt != null && endPt != null) calculate()
        }
        topBar.addView(modeBtn, LinearLayout.LayoutParams(dp(72), dp(38)))
        root.addView(topBar)

        // 内容区（大屏限宽居中）
        val body = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(14), dp(4), dp(14), dp(12))
        }

        // Key 状态提示
        val keyStatus = TextView(this).apply {
            textSize = 12f
            setTextColor(if (Keys.hasGoogle(this@GoogleOverseasPlannerActivity)) S.CYAN else S.AMBER)
            text = if (Keys.hasGoogle(this@GoogleOverseasPlannerActivity))
                "Google Key ${Keys.mask(Keys.google(this@GoogleOverseasPlannerActivity))} · WGS-84 坐标（Routes API v2）"
            else
                "未填 Google Key：当前将使用免 Key OSRM 全球路网兜底（可在「地图 Key」填写）"
            setPadding(dp(2), 0, dp(2), dp(8))
        }
        body.addView(keyStatus)

        startText = endpointRow("起点", "点击搜索或使用当前定位") { showSearchDialog(isStart = true) }
        body.addView(startText, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(6) })
        viasContainer = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        body.addView(viasContainer)
        endText = endpointRow("终点", "输入海外地点名称（如 Tokyo Station）") { showSearchDialog(isStart = false) }
        body.addView(endText, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(8) })

        val btnRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        btnRow.addView(pillBtn("当前定位", S.CARD_SOLID) { useCurrentLocationAsStart() }, LinearLayout.LayoutParams(0, dp(42), 0.9f).apply { rightMargin = dp(6) })
        btnRow.addView(pillBtn("+ 途经点", S.CARD_SOLID) { showSearchDialog(isStart = false, isVia = true) }, LinearLayout.LayoutParams(0, dp(42), 0.9f).apply { rightMargin = dp(6) })
        btnRow.addView(pillBtn("交换", S.CARD_SOLID) { swapEndpoints() }, LinearLayout.LayoutParams(dp(56), dp(42)).apply { rightMargin = dp(6) })
        btnRow.addView(pillBtn("规划路线", S.PINK) { calculate() }.apply { setTextColor(Color.WHITE) }, LinearLayout.LayoutParams(0, dp(42), 1.1f))
        body.addView(btnRow, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(8) })

        statusText = TextView(this).apply {
            text = "选择海外起终点后规划；导航期间使用 BLE 协议同步圆屏小地图与转向"
            textSize = 12f
            setTextColor(S.SUB)
            setPadding(dp(2), dp(2), dp(2), dp(6))
        }
        body.addView(statusText)

        previewView = RoutePreviewCanvas()
        body.addView(previewView, LinearLayout.LayoutParams(-1, 0, 1f).apply {
            bottomMargin = dp(8)
            // minimum height handled in layout
        })

        altRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        body.addView(HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            addView(altRow)
        }, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(8) })

        actionsRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            visibility = View.GONE
        }
        actionsRow.addView(pillBtn("模拟导航", S.CARD_SOLID) { begin(true) }, LinearLayout.LayoutParams(0, dp(46), 1f).apply { rightMargin = dp(10) })
        actionsRow.addView(pillBtn("开始导航", S.PINK) { begin(false) }.apply { setTextColor(Color.WHITE) }, LinearLayout.LayoutParams(0, dp(46), 1.4f))
        body.addView(actionsRow)

        root.addView(body, LinearLayout.LayoutParams(-1, 0, 1f))
        setContentView(root)

        useCurrentLocationAsStart(silent = true)
    }

    override fun onDestroy() {
        worker.shutdownNow()
        bgBitmap?.recycle()
        bgBitmap = null
        super.onDestroy()
    }

    private fun useCurrentLocationAsStart(silent: Boolean = false) {
        val hasFine = checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        val hasCoarse = checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
        if (!hasFine && !hasCoarse) {
            if (!silent) Toast.makeText(this, "请先授予定位权限", Toast.LENGTH_SHORT).show()
            return
        }
        val lm = getSystemService(LOCATION_SERVICE) as? LocationManager ?: return
        val loc = runCatching { lm.getLastKnownLocation(LocationManager.GPS_PROVIDER) }.getOrNull()
            ?: runCatching { lm.getLastKnownLocation(LocationManager.NETWORK_PROVIDER) }.getOrNull()
        if (loc != null) {
            startPt = MotorPoint(loc.latitude, loc.longitude, "当前位置")
            startText.text = "起点：当前位置 (%.4f, %.4f)".format(loc.latitude, loc.longitude)
        } else if (!silent) {
            Toast.makeText(this, "暂未获取到定位，请手动搜索起点", Toast.LENGTH_SHORT).show()
        }
    }

    private fun swapEndpoints() {
        val t = startPt; startPt = endPt; endPt = t
        startText.text = startPt?.let { "起点：${it.name.ifBlank { "%.4f,%.4f".format(it.lat, it.lng) }}" } ?: "起点：点击搜索"
        endText.text = endPt?.let { "终点：${it.name.ifBlank { "%.4f,%.4f".format(it.lat, it.lng) }}" } ?: "终点：点击搜索"
    }

    private fun loadHistory(): MutableList<GoogleOverseas.PlaceResult> {
        val sp = getSharedPreferences("motonav_overseas_history", MODE_PRIVATE)
        val raw = sp.getString("places", "[]").orEmpty()
        val out = ArrayList<GoogleOverseas.PlaceResult>()
        runCatching {
            val arr = org.json.JSONArray(raw)
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                out.add(GoogleOverseas.PlaceResult(
                    name = o.optString("name"),
                    address = o.optString("address"),
                    lat = o.optDouble("lat"),
                    lng = o.optDouble("lng"),
                    placeId = o.optString("placeId")
                ))
            }
        }
        return out
    }

    private fun saveHistoryItem(p: GoogleOverseas.PlaceResult) {
        val list = loadHistory()
        list.removeAll { it.name == p.name && kotlin.math.abs(it.lat - p.lat) < 1e-4 && kotlin.math.abs(it.lng - p.lng) < 1e-4 }
        list.add(0, p)
        val trimmed = list.take(20)
        val arr = org.json.JSONArray()
        trimmed.forEach {
            arr.put(org.json.JSONObject().apply {
                put("name", it.name); put("address", it.address)
                put("lat", it.lat); put("lng", it.lng); put("placeId", it.placeId)
            })
        }
        getSharedPreferences("motonav_overseas_history", MODE_PRIVATE).edit().putString("places", arr.toString()).apply()
    }

    private fun clearHistory() {
        getSharedPreferences("motonav_overseas_history", MODE_PRIVATE).edit().remove("places").apply()
    }

    private fun rebuildVias() {
        viasContainer.removeAllViews()
        viaPts.forEachIndexed { idx, p ->
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
                background = S.round(this@GoogleOverseasPlannerActivity, S.CARD_SOLID, 10f)
                setPadding(dp(12), dp(7), dp(8), dp(7))
            }
            row.addView(TextView(this).apply {
                text = "途经${idx + 1}：${p.name}"
                textSize = 13f; setTextColor(S.CYAN)
            }, LinearLayout.LayoutParams(0, -2, 1f))
            row.addView(TextView(this).apply {
                text = "移除"
                textSize = 12f; setTextColor(S.SUB); setPadding(dp(8), dp(4), dp(8), dp(4))
                setOnClickListener { viaPts.removeAt(idx); rebuildVias() }
            })
            viasContainer.addView(row, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(5) })
        }
    }

    private fun showSearchDialog(isStart: Boolean, isVia: Boolean = false) {
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(18), dp(14), dp(18), dp(10))
        }
        val input = EditText(this).apply {
            hint = if (isStart) "输入起点名称或地址" else "输入目的地（如 Shibuya / Eiffel Tower）"
            setTextColor(S.TEXT)
            setHintTextColor(S.SUB)
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_SEARCH
        }
        val listWrap = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val info = TextView(this).apply {
            text = "输入关键词后点搜索"
            textSize = 12f
            setTextColor(S.SUB)
            setPadding(0, dp(8), 0, dp(6))
        }
        val dlg = AlertDialog.Builder(this, android.app.AlertDialog.THEME_DEVICE_DEFAULT_DARK)
            .setTitle(when { isVia -> "添加途经点"; isStart -> "搜索起点"; else -> "搜索终点" })
            .setView(box)
            .setNegativeButton("取消", null)
            .create()

        fun renderPlaces(items: List<GoogleOverseas.PlaceResult>, header: String) {
            listWrap.removeAllViews()
            info.text = header
            items.forEach { p ->
                val row = LinearLayout(this).apply {
                    orientation = LinearLayout.VERTICAL
                    setPadding(dp(10), dp(10), dp(10), dp(10))
                    background = S.round(this@GoogleOverseasPlannerActivity, S.CARD_SOLID, 10f)
                    setOnClickListener {
                        saveHistoryItem(p)
                        val mp = MotorPoint(p.lat, p.lng, p.name, p.placeId)
                        when {
                            isVia -> { viaPts.add(mp); rebuildVias() }
                            isStart -> { startPt = mp; startText.text = "起点：${p.name}" }
                            else -> { endPt = mp; endText.text = "终点：${p.name}" }
                        }
                        dlg.dismiss()
                    }
                }
                row.addView(TextView(this).apply { text = p.name; textSize = 14f; typeface = S.BOLD; setTextColor(S.TEXT) })
                if (p.address.isNotBlank()) {
                    row.addView(TextView(this).apply { text = p.address; textSize = 12f; setTextColor(S.SUB) })
                }
                listWrap.addView(row, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(6) })
            }
        }

        val clearHistoryBtn = pillBtn("清空历史", S.CARD_SOLID) {
            clearHistory()
            renderPlaces(emptyList(), "已清空搜索历史")
        }.apply { visibility = View.GONE }

        val initialHistory = loadHistory()
        if (initialHistory.isNotEmpty()) {
            renderPlaces(initialHistory, "最近搜索（${initialHistory.size} 条，点击直接使用）：")
            clearHistoryBtn.visibility = View.VISIBLE
        }

        fun runSearch() {
            val q = input.text.toString().trim()
            if (q.isEmpty()) {
                val h = loadHistory()
                renderPlaces(h, if (h.isNotEmpty()) "最近搜索（${h.size} 条）：" else "输入关键词后点搜索")
                clearHistoryBtn.visibility = if (h.isNotEmpty()) View.VISIBLE else View.GONE
                return
            }
            clearHistoryBtn.visibility = View.GONE
            info.text = "正在搜索…"
            listWrap.removeAllViews()
            val bias = startPt
            worker.execute {
                val res = runCatching {
                    GoogleOverseas.searchPlaces(this, q, bias?.lat ?: 0.0, bias?.lng ?: 0.0)
                }.getOrDefault(emptyList())
                main.post {
                    if (isFinishing || isDestroyed) return@post
                    if (res.isEmpty()) {
                        info.text = "未找到地点，请换个关键词"
                        return@post
                    }
                    renderPlaces(res, "找到 ${res.size} 个结果：")
                }
            }
        }

        input.setOnEditorActionListener { _, id, _ -> if (id == EditorInfo.IME_ACTION_SEARCH) { runSearch(); true } else false }
        box.addView(input)
        val actRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        actRow.addView(pillBtn("搜索", S.PINK) { runSearch() }.apply { setTextColor(Color.WHITE) }, LinearLayout.LayoutParams(0, dp(40), 1f))
        actRow.addView(clearHistoryBtn, LinearLayout.LayoutParams(dp(92), dp(40)).apply { leftMargin = dp(8) })
        box.addView(actRow, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
        box.addView(info)
        box.addView(ScrollView(this).apply { addView(listWrap) }, LinearLayout.LayoutParams(-1, dp(260)))
        dlg.show()
    }

    private fun calculate() {
        val s = startPt; val e = endPt
        if (s == null || e == null) {
            Toast.makeText(this, "请先选择起点和终点", Toast.LENGTH_SHORT).show()
            return
        }
        statusText.text = "正在算路（Google Routes API v2）…"
        actionsRow.visibility = View.GONE
        altRow.removeAllViews()
        val req = MotorRequest(s, e, viaPts.toList())
        worker.execute {
            val result = runCatching { GoogleOverseas.loadRoutes(this, req, twoWheeler = twoWheeler) }
            main.post {
                if (isFinishing || isDestroyed) return@post
                result.onSuccess { res ->
                    routes = res.routes
                    lastSourceLabel = res.sourceLabel
                    selectedIdx = 0
                    statusText.text = "${res.sourceLabel} · 共 ${routes.size} 条路线"
                    rebuildAlternatives()
                    selectRoute(0)
                }.onFailure { err ->
                    statusText.text = "算路失败：${err.message}"
                }
            }
        }
    }

    private fun rebuildAlternatives() {
        altRow.removeAllViews()
        routes.forEachIndexed { idx, r ->
            val km = "%.1f km".format(r.distance / 1000.0)
            val min = (r.seconds / 60).coerceAtLeast(1)
            val btn = TextView(this).apply {
                text = "方案${idx + 1} · $km · ${min}分钟"
                textSize = 13f
                typeface = if (idx == selectedIdx) S.BOLD else S.MEDIUM
                setTextColor(if (idx == selectedIdx) Color.WHITE else S.TEXT)
                setPadding(dp(14), dp(8), dp(14), dp(8))
                background = S.round(this@GoogleOverseasPlannerActivity, if (idx == selectedIdx) S.PINK else S.CARD_SOLID, 16f)
                setOnClickListener { selectRoute(idx) }
            }
            altRow.addView(btn, LinearLayout.LayoutParams(-2, -2).apply { rightMargin = dp(8) })
        }
    }

    private fun selectRoute(idx: Int) {
        if (idx !in routes.indices) return
        selectedIdx = idx
        rebuildAlternatives()
        actionsRow.visibility = View.VISIBLE
        val r = routes[idx]
        previewView.setRoute(r)
        fetchStaticBackground(r)
    }

    private fun fetchStaticBackground(route: WebMotorRoute) {
        if (!Keys.hasGoogle(this) || route.points.size < 2) return
        var minLat = 90.0; var maxLat = -90.0; var minLng = 180.0; var maxLng = -180.0
        for (p in route.points) {
            if (p[0] < minLat) minLat = p[0]; if (p[0] > maxLat) maxLat = p[0]
            if (p[1] < minLng) minLng = p[1]; if (p[1] > maxLng) maxLng = p[1]
        }
        val cLat = (minLat + maxLat) / 2.0
        val cLng = (minLng + maxLng) / 2.0
        val spanM = maxOf(abs(maxLat - minLat) * 111000.0, abs(maxLng - minLng) * 111000.0 * kotlin.math.cos(Math.toRadians(cLat))) * 1.25
        val zoom = GoogleOverseas.zoomForMeters(cLat, spanM, 640)
        worker.execute {
            val bmp = GoogleOverseas.fetchStaticMapBitmap(this, cLat, cLng, zoom, 640, satellite = false)
            main.post {
                if (isFinishing || isDestroyed || bmp == null) return@post
                bgBitmap?.recycle()
                bgBitmap = bmp
                previewView.setBackgroundMap(bmp, cLat, cLng, zoom)
            }
        }
    }

    private fun begin(emulate: Boolean) {
        val r = routes.getOrNull(selectedIdx) ?: return
        GoogleOverseasGuide.start(this, r, emulate, isTwoWheeler = twoWheeler, srcLabel = lastSourceLabel)
        startActivity(Intent(this, GoogleOverseasNavActivity::class.java))
    }

    private fun endpointRow(prefix: String, hint: String, onClick: () -> Unit) = TextView(this).apply {
        text = "$prefix：$hint"
        textSize = 14f
        setTextColor(S.TEXT)
        setPadding(dp(14), dp(12), dp(14), dp(12))
        background = S.round(this@GoogleOverseasPlannerActivity, S.CARD_SOLID, 12f)
        setOnClickListener { onClick() }
    }

    private fun pillBtn(t: String, bg: Int, onClick: () -> Unit) = TextView(this).apply {
        text = t
        textSize = 13f
        typeface = S.BOLD
        setTextColor(S.TEXT)
        gravity = Gravity.CENTER
        background = S.round(this@GoogleOverseasPlannerActivity, bg, 12f)
        setOnClickListener { onClick() }
    }

    /** 轻量原生路线预览画布（叠加 Google Static Maps 底图，免 GMS 依赖，折叠屏自适应）。 */
    private inner class RoutePreviewCanvas : View(this) {
        private var route: WebMotorRoute? = null
        private var mapBmp: Bitmap? = null
        private var bmpLat = 0.0
        private var bmpLng = 0.0
        private var bmpZoom = 12
        private val linePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = S.CYAN; strokeWidth = dp(4).toFloat(); style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
        }
        private val dotStart = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor("#3DDC84") }
        private val dotEnd = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = S.PINK }
        private val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = S.CARD_SOLID }

        fun setRoute(r: WebMotorRoute) { route = r; mapBmp = null; invalidate() }
        fun setBackgroundMap(bmp: Bitmap, lat: Double, lng: Double, zoom: Int) {
            mapBmp = bmp; bmpLat = lat; bmpLng = lng; bmpZoom = zoom; invalidate()
        }

        private fun mercatorX(lng: Double, zoom: Int): Double = (lng + 180.0) / 360.0 * (256.0 * Math.pow(2.0, zoom.toDouble()))
        private fun mercatorY(lat: Double, zoom: Int): Double {
            val sinLat = kotlin.math.sin(Math.toRadians(lat.coerceIn(-85.0511, 85.0511)))
            val y = 0.5 - kotlin.math.ln((1 + sinLat) / (1 - sinLat)) / (4 * Math.PI)
            return y * (256.0 * Math.pow(2.0, zoom.toDouble()))
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val w = width.toFloat(); val h = height.toFloat()
            canvas.drawRoundRect(0f, 0f, w, h, dp(14).toFloat(), dp(14).toFloat(), bgPaint)
            val pts = route?.points ?: return
            if (pts.size < 2) return
            val bmp = mapBmp
            if (bmp != null && !bmp.isRecycled) {
                val side = minOf(w, h)
                val left = (w - side) / 2f
                val top = (h - side) / 2f
                val dst = android.graphics.RectF(left, top, left + side, top + side)
                canvas.drawBitmap(bmp, null, dst, null)
                val cx = mercatorX(bmpLng, bmpZoom)
                val cy = mercatorY(bmpLat, bmpZoom)
                val s = side / bmp.width.toDouble()
                fun px(p: DoubleArray) = (left + side / 2.0 + (mercatorX(p[1], bmpZoom) - cx) * s).toFloat()
                fun py(p: DoubleArray) = (top + side / 2.0 + (mercatorY(p[0], bmpZoom) - cy) * s).toFloat()
                val path = Path()
                path.moveTo(px(pts.first()), py(pts.first()))
                for (i in 1 until pts.size) path.lineTo(px(pts[i]), py(pts[i]))
                canvas.drawPath(path, linePaint)
                canvas.drawCircle(px(pts.first()), py(pts.first()), dp(6).toFloat(), dotStart)
                canvas.drawCircle(px(pts.last()), py(pts.last()), dp(7).toFloat(), dotEnd)
                return
            }
            var minLat = 90.0; var maxLat = -90.0; var minLng = 180.0; var maxLng = -180.0
            for (p in pts) {
                if (p[0] < minLat) minLat = p[0]; if (p[0] > maxLat) maxLat = p[0]
                if (p[1] < minLng) minLng = p[1]; if (p[1] > maxLng) maxLng = p[1]
            }
            val pad = dp(26).toFloat()
            val dLat = (maxLat - minLat).coerceAtLeast(1e-5)
            val dLng = (maxLng - minLng).coerceAtLeast(1e-5)
            val scale = minOf((w - pad * 2) / dLng.toFloat(), (h - pad * 2) / dLat.toFloat())
            val ox = (w - dLng.toFloat() * scale) / 2f
            val oy = (h - dLat.toFloat() * scale) / 2f
            fun px(p: DoubleArray) = ox + ((p[1] - minLng) * scale).toFloat()
            fun py(p: DoubleArray) = oy + ((maxLat - p[0]) * scale).toFloat()

            val path = Path()
            path.moveTo(px(pts.first()), py(pts.first()))
            for (i in 1 until pts.size) path.lineTo(px(pts[i]), py(pts[i]))
            canvas.drawPath(path, linePaint)
            canvas.drawCircle(px(pts.first()), py(pts.first()), dp(6).toFloat(), dotStart)
            canvas.drawCircle(px(pts.last()), py(pts.last()), dp(7).toFloat(), dotEnd)
        }
    }
}
