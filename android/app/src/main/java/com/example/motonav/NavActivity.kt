package com.example.motonav

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.text.SpannableString
import android.text.Spanned
import android.text.TextUtils
import android.text.style.AbsoluteSizeSpan
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.activity.OnBackPressedCallback
import androidx.appcompat.app.AppCompatActivity
import com.amap.api.navi.AMapNavi
import com.amap.api.navi.AMapNaviView
import com.amap.api.navi.AMapNaviViewListener
import com.amap.api.navi.AMapNaviViewOptions
import java.lang.reflect.Proxy
import java.util.Calendar

/**
 * 版本：跟随 App 版本，见 MainActivity.kt 里的 APP_VERSION（v3.0 新增）
 *
 * 导航页（代替高德组件的导航界面）：
 * - 底图用高德导航地图（隐藏高德自带的按钮和面板），白天/夜间跟小地图的夜间配色设置走
 * - 上面是自己画的霓虹风界面：顶部转向卡片（箭头角度跟随路口、距离、路名、车道），
 *   左侧车速和测速牌，底部剩余里程/时间/到达时间 + 全览、静音、退出
 * - 按 1080×1200 这种接近正方形的屏幕排版：隐藏状态栏，卡片都尽量扁，中间留给地图
 * - 退出要长按（防误触）；按返回键要连按两次
 * - v3.2 模拟导航时底栏多出“暂停/继续”和“模拟车速”（40/60/100/150 循环）两个按钮
 * 导航数据全部来自 NaviBridge（同一份数据也在发给圆屏）。
 */
class NavActivity : AppCompatActivity() {
    private val S = NavStyle
    private fun dp(v: Int) = S.dpi(this, v)
    private val handler = Handler(Looper.getMainLooper())

    private lateinit var naviView: AMapNaviView
    private var navi: AMapNavi? = null
    private var emulate = false
    private var destName = ""

    private lateinit var root: FrameLayout
    private lateinit var turnCard: LinearLayout
    private lateinit var mapStatus: TextView
    private lateinit var arrowBox: FrameLayout
    private lateinit var arrow: TurnArrowView
    private lateinit var distText: TextView
    private lateinit var roadText: TextView
    private lateinit var laneView: LaneView
    private lateinit var laneBox: FrameLayout
    private lateinit var sideCol: LinearLayout
    private lateinit var speedNum: TextView
    private lateinit var speedBox: LinearLayout
    private lateinit var camBox: LinearLayout
    private lateinit var camSign: TextView
    private lateinit var camDist: TextView
    private lateinit var lightChip: TextView
    private lateinit var bottomBar: LinearLayout
    private lateinit var remainText: TextView
    private lateinit var etaText: TextView
    private lateinit var overviewBtn: TextView
    private lateinit var muteBtn: TextView
    private lateinit var arrivedCard: LinearLayout

    private var overview = false
    private var muted = false
    // v3.2 模拟导航：暂停 / 继续，车速可调
    private var paused = false
    private val emuSpeeds = intArrayOf(40, 60, 100, 150)
    private var emuIdx = 1
    private var pauseBtn: TextView? = null
    private var emuSpeedBtn: TextView? = null
    private var exited = false
    private var lastBack = 0L
    private var arrivedAt = 0L
    private var nearShown: Boolean? = null

    @Suppress("DEPRECATION")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        supportActionBar?.hide()
        emulate = intent.getBooleanExtra("emu", false)
        destName = intent.getStringExtra("dest") ?: ""
        muted = getSharedPreferences("motonav", Context.MODE_PRIVATE).getBoolean("nav_muted", false)

        // 全屏：隐藏状态栏（方屏省下一条），地图铺到底
        window.navigationBarColor = Color.TRANSPARENT
        if (Build.VERSION.SDK_INT >= 30) {
            window.setDecorFitsSystemWindows(false)
            window.insetsController?.let {
                it.hide(WindowInsets.Type.statusBars())
                it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            }
        } else {
            window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
                View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or View.SYSTEM_UI_FLAG_FULLSCREEN
        }

        root = FrameLayout(this).apply { setBackgroundColor(S.BG) }
        naviView = AMapNaviView(this, makeOptions())
        naviView.onCreate(savedInstanceState)
        root.addView(naviView, FrameLayout.LayoutParams(-1, -1))
        try { naviView.setAMapNaviViewListener(makeViewListener()) } catch (_: Throwable) {}
        // v4.5 按导入的分享路线导航：原路线在手机地图上画成橙色细线（导航路线盖在上面，分开的地方才看得到）
        ShareGuide.route?.takeIf { !it.endpointsOnly }?.let { r ->
            try {
                naviView.map?.addPolyline(com.amap.api.maps.model.PolylineOptions()
                    .addAll(r.pts.map { com.amap.api.maps.model.LatLng(it[0], it[1]) })
                    .width(S.dp(this, 5f)).color(Color.parseColor("#E6FF9500")).zIndex(1f))
            } catch (_: Throwable) {}
        }

        // 顶部一条渐暗，让卡片和地图分开
        root.addView(View(this).apply {
            background = GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,
                intArrayOf(Color.parseColor("#990E0A14"), Color.TRANSPARENT))
        }, FrameLayout.LayoutParams(-1, dp(150)))

        buildTurnCard()
        mapStatus = TextView(this).apply { textSize=11f; setTextColor(S.SUB); maxLines=3; setPadding(0,dp(6),0,0) }
        turnCard.addView(mapStatus)
        buildSide()
        buildBottomBar()
        buildArrived()
        setContentView(root)

        root.setOnApplyWindowInsetsListener { _, ins ->
            var top: Int; var bottom: Int
            if (Build.VERSION.SDK_INT >= 30) {
                val sb = ins.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
                top = sb.top; bottom = sb.bottom
            } else { top = ins.systemWindowInsetTop; bottom = ins.systemWindowInsetBottom }
            (turnCard.layoutParams as FrameLayout.LayoutParams).topMargin = top + dp(8)
            (bottomBar.layoutParams as FrameLayout.LayoutParams).bottomMargin = bottom + dp(8)
            turnCard.requestLayout(); bottomBar.requestLayout()
            ins
        }
        turnCard.addOnLayoutChangeListener { _, _, _, _, b, _, _, _, _ ->
            turnCardBottomPx = b
            updateCrossViewportLayout()
        }
        naviView.addOnLayoutChangeListener { _, l, t, r, b, ol, ot, or2, ob ->
            if (r - l != or2 - ol || b - t != ob - ot) {
                applyCrossViewOptions(r - l, b - t)
            }
        }

        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                val t = SystemClock.elapsedRealtime()
                if (t - lastBack < 2000) exitNav()
                else { lastBack = t; Toast.makeText(this@NavActivity, "再按一次返回退出导航", Toast.LENGTH_SHORT).show() }
            }
        })

        startNavi()
        handler.post(refresh)
    }

    // ================= 高德导航地图 =================

    private var modeCrossRect = android.graphics.Rect(0, 0, 0, 0)
    private var appliedCrossVoRect = android.graphics.Rect(0, 0, 0, 0)
    private var turnCardBottomPx = 0
    private var crossLayoutShifted = false

    private fun computeCrossRect(viewW: Int, viewH: Int): android.graphics.Rect {
        val dm = resources.displayMetrics
        val cw = (if (viewW > 200) viewW else dm.widthPixels).coerceAtLeast(720)
        val chFull = (if (viewH > 200) viewH else dm.heightPixels).coerceAtLeast(800)
        // 锚定在 AMapNaviView 顶部 y=0（高德 SDK 原生 100% 生效坐标，保证 TextureView 从 y=0 完整渲染不裁顶），
        // 放大图激活时通过平移 naviView 到 turnCard 下方，使手机端与圆屏端均 100% 无遮挡、不缺顶
        val cH = (cw * 52 / 100).coerceIn(dp(170), chFull * 42 / 100)
        return android.graphics.Rect(0, 0, cw, cH)
    }

    private fun applyCrossViewOptions(viewW: Int, viewH: Int) {
        val rect = computeCrossRect(viewW, viewH)
        modeCrossRect = rect
        if (rect == appliedCrossVoRect) return
        try {
            val vo = (Refl.call(naviView, "getViewOptions").second as? AMapNaviViewOptions) ?: makeOptions()
            Refl.call(vo, "setModeCrossDisplayShow", true)
            Refl.call(vo, "setEyrieCrossLocation", modeCrossRect, modeCrossRect)
            Refl.call(vo, "setCrossLocation", modeCrossRect, modeCrossRect)
            Refl.call(naviView, "setViewOptions", vo)
            appliedCrossVoRect = rect
        } catch (_: Throwable) {}
    }

    private fun updateCrossViewportLayout() {
        val crossShowing = NaviBridge.modeCrossActive || lastMirroredCross != null
        val baseTop = if (turnCardBottomPx > 0) turnCardBottomPx else dp(140)
        val targetShift = if (crossShowing) (baseTop + dp(6)).toFloat() else 0f
        if (naviView.translationY != targetShift) {
            naviView.translationY = targetShift
        }
        val sideLp = sideCol.layoutParams as FrameLayout.LayoutParams
        val desiredSideTop = if (crossShowing && modeCrossRect.height() > 0) {
            baseTop + dp(6) + modeCrossRect.height() + dp(8)
        } else {
            baseTop + dp(10)
        }
        if (sideLp.topMargin != desiredSideTop) {
            sideLp.topMargin = desiredSideTop
            sideCol.requestLayout()
        }
        crossLayoutShifted = crossShowing
    }

    private fun makeOptions(): AMapNaviViewOptions {
        val o = AMapNaviViewOptions()
        o.setLayoutVisible(false)              // 不要高德自带的按钮和面板，界面我们自己画
        o.setAutoLockCar(true)                 // 拖动地图 6 秒后自动回到车头
        o.setTilt(30)
        // 下面这些不同版本 SDK 可能没有，用“试着调用”的方式，没有就跳过
        Refl.call(o, "setTrafficLine", true)
        Refl.call(o, "setTrafficLayerEnabled", true)
        Refl.call(o, "setAutoChangeZoom", true)
        Refl.call(o, "setPointToCenter", 0.5, 0.64)     // 车的位置偏下，前方的路多看一点
        Refl.call(o, "setLaneInfoShow", false)
        modeCrossRect = computeCrossRect(0, 0)
        Refl.call(o, "setModeCrossDisplayShow", true)
        Refl.call(o, "setEyrieCrossLocation", modeCrossRect, modeCrossRect)
        Refl.call(o, "setCrossLocation", modeCrossRect, modeCrossRect)
        Refl.call(o, "setRealCrossDisplay", true)
        Refl.call(o, "setTrafficBarEnabled", false)
        Refl.call(o, "setCompassEnabled", false)
        Refl.call(o, "setSettingMenuEnabled", false)
        Refl.call(o, "setCarBitmap", carBitmap())
        setNightStyle(o, MapFeeder.nightNow)
        return o
    }

    /** 夜间地图：新版本 SDK 用 setMapStyle(MapStyle.NIGHT, null)，老版本用 setNaviNight(true) */
    private fun setNightStyle(o: AMapNaviViewOptions, night: Boolean) {
        val names = listOf("com.amap.api.navi.enums.MapStyle", "com.amap.api.navi.MapStyle", "com.amap.api.navi.view.MapStyle")
        for (n in names) {
            try {
                val cls = Class.forName(n)
                val v = cls.enumConstants?.firstOrNull { (it as Enum<*>).name == (if (night) "NIGHT" else "NORMAL") } ?: continue
                for (m in o.javaClass.methods) {
                    if (m.name == "setMapStyle" && m.parameterTypes.size == 2 && m.parameterTypes[0] == cls) {
                        m.invoke(o, v, null); return
                    }
                }
            } catch (_: Throwable) {}
        }
        Refl.call(o, "setNaviNight", night)
        Refl.call(o, "setAutoNaviViewNightMode", false)
    }

    /** 地图上的车：白色箭头，粉色描边 */
    private fun carBitmap(): Bitmap {
        val s = dp(46)
        val b = Bitmap.createBitmap(s, s, Bitmap.Config.ARGB_8888)
        val c = Canvas(b)
        val p = Paint(Paint.ANTI_ALIAS_FLAG)
        val path = Path().apply {
            moveTo(s * 0.5f, s * 0.08f); lineTo(s * 0.86f, s * 0.9f); lineTo(s * 0.5f, s * 0.7f); lineTo(s * 0.14f, s * 0.9f); close()
        }
        p.style = Paint.Style.STROKE; p.strokeJoin = Paint.Join.ROUND
        p.color = Color.parseColor("#66FF4FB4"); p.strokeWidth = s * 0.16f; c.drawPath(path, p)
        p.color = S.PINK; p.strokeWidth = s * 0.07f; c.drawPath(path, p)
        p.style = Paint.Style.FILL; p.color = Color.WHITE; c.drawPath(path, p)
        return b
    }

    private fun startNavi() {
        try {
            val n = AMapNavi.getInstance(applicationContext)
            navi = n
            // 高德自带语音播报（静音时关掉）
            NaviVoice.load(this)                         // v3.8 按“导航语音”设置决定谁来播报
            NaviVoice.muted = muted
            NaviVoice.applyTo(n)
            ShareGuide.naviType = if (emulate) 2 else 1               // v4.5
            Refl.call(n, "setMultipleRouteNaviMode", ShareGuide.route?.isTravel != true && NaviBridge.directRouteMode != LocalRouting.BICYCLE)
            if (emulate) n.setEmulatorNaviSpeed(emuSpeeds[emuIdx])
            if (!NaviBridge.beginNavigation(emulate)) {
                Toast.makeText(this,"导航会话已结束，请返回重新规划路线",Toast.LENGTH_LONG).show()
                return
            }
            if (n.startNavi(if (emulate) 2 else 1)) {
                RideRecorder.start("导航",destName,emulate)
            } else {
                NaviBridge.navigationStartFailed()
                Toast.makeText(this,"导航启动失败，请返回重新规划路线",Toast.LENGTH_LONG).show()
            }
        } catch (e: Exception) {
            NaviBridge.navigationStartFailed()
            Toast.makeText(this, "导航启动失败：${e.message}", Toast.LENGTH_LONG).show()
        }
    }

    /** 只关心“地图是否锁定在车头”，其余回调忽略 */
    private fun makeViewListener(): AMapNaviViewListener =
        Proxy.newProxyInstance(AMapNaviViewListener::class.java.classLoader, arrayOf(AMapNaviViewListener::class.java)) { proxy, m, args ->
            when (m.name) {
                "onLockMap" -> {
                    val locked = args?.getOrNull(0) as? Boolean ?: true
                    handler.post { if (locked) { overview = false; styleOverview() } }
                }
                "hashCode" -> return@newProxyInstance System.identityHashCode(proxy)
                "equals" -> return@newProxyInstance (proxy === args?.getOrNull(0))
                "toString" -> return@newProxyInstance "MotoNavViewListener"
            }
            when (m.returnType) {
                java.lang.Boolean.TYPE -> false
                Integer.TYPE -> 0
                else -> null
            }
        } as AMapNaviViewListener

    // ================= 界面 =================

    private fun buildTurnCard() {
        turnCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = S.round(this@NavActivity, S.CARD, 22f, S.STROKE)
            elevation = S.dp(this@NavActivity, 10f)
            setPadding(dp(10), dp(10), dp(14), dp(10))
        }
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        arrowBox = FrameLayout(this).apply { background = S.gradient(this@NavActivity, 18f) }
        arrow = TurnArrowView(this)
        arrowBox.addView(arrow, FrameLayout.LayoutParams(-1, -1).apply { setMargins(dp(6), dp(6), dp(6), dp(6)) })
        row.addView(arrowBox, LinearLayout.LayoutParams(dp(72), dp(72)))
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(14), 0, 0, 0) }
        distText = TextView(this).apply {
            setTextColor(S.TEXT); typeface = S.NUM; textSize = 40f; includeFontPadding = false; isSingleLine = true
        }
        roadText = TextView(this).apply {
            setTextColor(S.TEXT); typeface = S.MEDIUM; textSize = 17f; isSingleLine = true
            ellipsize = TextUtils.TruncateAt.END; setPadding(0, dp(2), 0, 0)
            text = "正在开始导航…"
        }
        col.addView(distText); col.addView(roadText)
        row.addView(col, LinearLayout.LayoutParams(0, -2, 1f))
        turnCard.addView(row)
        laneView = LaneView(this)
        laneBox = FrameLayout(this).apply { visibility = View.GONE; setPadding(0, dp(8), 0, 0) }
        laneBox.addView(laneView, FrameLayout.LayoutParams(-2, dp(30), Gravity.CENTER_HORIZONTAL))
        turnCard.addView(laneBox, LinearLayout.LayoutParams(-1, -2))
        root.addView(turnCard, FrameLayout.LayoutParams(-1, -2, Gravity.TOP).apply {
            leftMargin = dp(10); rightMargin = dp(10); topMargin = dp(10)
        })
    }

    private fun buildSide() {
        sideCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER_HORIZONTAL }
        // 车速
        speedBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER
            background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(S.CARD); setStroke(dp(2), S.STROKE) }
            elevation = S.dp(this@NavActivity, 8f)
        }
        speedNum = TextView(this).apply {
            setTextColor(S.TEXT); typeface = S.NUM; textSize = 22f; includeFontPadding = false; gravity = Gravity.CENTER; text = "--"
        }
        speedBox.addView(speedNum)
        speedBox.addView(TextView(this).apply { text = "km/h"; textSize = 9f; setTextColor(S.SUB); gravity = Gravity.CENTER })
        sideCol.addView(speedBox, LinearLayout.LayoutParams(dp(60), dp(60)))
        // 测速牌
        camBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER_HORIZONTAL; visibility = View.GONE }
        camSign = TextView(this).apply {
            setTextColor(Color.BLACK); typeface = S.NUM; textSize = 20f; gravity = Gravity.CENTER; includeFontPadding = false
            background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(Color.WHITE); setStroke(dp(5), S.RED) }
            elevation = S.dp(this@NavActivity, 8f)
        }
        camDist = TextView(this).apply {
            setTextColor(Color.WHITE); textSize = 12f; typeface = S.BOLD; gravity = Gravity.CENTER
            background = S.round(this@NavActivity, S.CARD, 9f); setPadding(dp(6), dp(1), dp(6), dp(1))
        }
        camBox.addView(camSign, LinearLayout.LayoutParams(dp(54), dp(54)))
        camBox.addView(camDist, LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(4) })
        sideCol.addView(camBox, LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(10) })
        // v3.1 前方红绿灯
        lightChip = TextView(this).apply {
            textSize = 12f; typeface = S.BOLD; setTextColor(Color.WHITE); gravity = Gravity.CENTER
            background = S.round(this@NavActivity, S.CARD, 12f, S.STROKE)
            setPadding(dp(8), dp(4), dp(8), dp(4)); visibility = View.GONE
        }
        sideCol.addView(lightChip, LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(10) })
        // v6 圆屏信号灯预览开关（点按切换：关 → 多灯 → 单灯）
        val previewBtn = TextView(this).apply {
            text = "灯效\n实况"
            textSize = 11f; typeface = S.BOLD; setTextColor(S.CYAN); gravity = Gravity.CENTER
            background = S.round(this@NavActivity, S.CARD, 12f, S.STROKE)
            setPadding(dp(8), dp(5), dp(8), dp(5))
            setOnClickListener {
                val m = AmapAutoTrafficReceiver.cyclePreviewMode()
                text = when (m) {
                    1 -> "灯效\n多灯"
                    2 -> "灯效\n单灯"
                    else -> "灯效\n实况"
                }
                setTextColor(if (m == 0) S.CYAN else S.GREEN)
                val tip = when (m) {
                    1 -> "圆屏预览：多方向信号灯倒计时"
                    2 -> "圆屏预览：单方向信号灯倒计时"
                    else -> "已切回实况信号灯"
                }
                Toast.makeText(this@NavActivity, tip, Toast.LENGTH_SHORT).show()
            }
        }
        sideCol.addView(previewBtn, LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(10) })
        root.addView(sideCol, FrameLayout.LayoutParams(-2, -2, Gravity.TOP or Gravity.START).apply {
            leftMargin = dp(12); topMargin = dp(140)
        })
    }

    private fun circleBtn(t: String, size: Float, color: Int) = TextView(this).apply {
        text = t; textSize = size; setTextColor(color); gravity = Gravity.CENTER; typeface = S.BOLD
        background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(S.CARD2) }
    }

    private fun buildBottomBar() {
        bottomBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            background = S.round(this@NavActivity, S.CARD, 22f, S.STROKE)
            elevation = S.dp(this@NavActivity, 10f)
            setPadding(dp(16), dp(8), dp(8), dp(8))
        }
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        remainText = TextView(this).apply {
            setTextColor(S.TEXT); typeface = S.BOLD; textSize = 18f; isSingleLine = true; ellipsize = TextUtils.TruncateAt.END
        }
        etaText = TextView(this).apply {
            setTextColor(S.SUB); textSize = 12.5f; isSingleLine = true; ellipsize = TextUtils.TruncateAt.END
        }
        col.addView(remainText); col.addView(etaText)
        bottomBar.addView(col, LinearLayout.LayoutParams(0, -2, 1f))
        overviewBtn = circleBtn("全览", 12f, S.CYAN).apply { setOnClickListener { toggleOverview() } }
        muteBtn = circleBtn("", 12f, S.TEXT).apply { setOnClickListener { toggleMute() } }
        val exitBtn = circleBtn("✕", 18f, S.RED).apply {
            setOnClickListener { Toast.makeText(this@NavActivity, "长按退出导航", Toast.LENGTH_SHORT).show() }
            setOnLongClickListener { exitNav(); true }
        }
        // v3.2 模拟导航时多两个按钮：暂停/继续、模拟车速
        val btns = ArrayList<TextView>()
        if (emulate) {
            pauseBtn = circleBtn("暂停", 12f, S.AMBER).apply { setOnClickListener { togglePause() } }
            emuSpeedBtn = circleBtn("${emuSpeeds[emuIdx]}", 13f, S.CYAN).apply { setOnClickListener { cycleEmuSpeed() } }
            btns += pauseBtn!!; btns += emuSpeedBtn!!
        }
        btns += overviewBtn; btns += muteBtn; btns += exitBtn
        val bs = if (emulate) dp(42) else dp(46)
        for (b in btns) bottomBar.addView(b, LinearLayout.LayoutParams(bs, bs).apply { leftMargin = dp(if (emulate) 5 else 6) })
        root.addView(bottomBar, FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM).apply {
            leftMargin = dp(10); rightMargin = dp(10); bottomMargin = dp(10)
        })
        styleOverview(); styleMute()
    }

    private fun buildArrived() {
        arrivedCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER
            background = S.round(this@NavActivity, S.CARD_SOLID, 24f, S.PINK, 2f)
            elevation = S.dp(this@NavActivity, 14f)
            setPadding(dp(24), dp(20), dp(24), dp(20))
            visibility = View.GONE
        }
        arrivedCard.addView(TextView(this).apply { text = "已到达"; textSize = 26f; typeface = S.BOLD; setTextColor(S.PINK); gravity = Gravity.CENTER })
        arrivedCard.addView(TextView(this).apply {
            text = destName; textSize = 15f; setTextColor(S.TEXT); gravity = Gravity.CENTER; setPadding(0, dp(6), 0, 0)
        })
        root.addView(arrivedCard, FrameLayout.LayoutParams(-2, -2, Gravity.CENTER))
        buildSuggest()
    }

    // ---- v4.9 更快路线提示：高德发现更快的路时弹出，点“换这条”切换（30 秒没点自动收起） ----
    private lateinit var suggestCard: LinearLayout
    private lateinit var suggestText: TextView
    private fun buildSuggest() {
        suggestCard = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            background = S.round(this@NavActivity, S.CARD_SOLID, 18f, S.GREEN, 2f)
            elevation = S.dp(this@NavActivity, 12f)
            setPadding(dp(16), dp(10), dp(10), dp(10))
            visibility = View.GONE
        }
        suggestText = TextView(this).apply { textSize = 15f; setTextColor(S.TEXT); typeface = S.MEDIUM }
        suggestCard.addView(suggestText, LinearLayout.LayoutParams(0, -2, 1f))
        val yes = TextView(this).apply {
            text = "换这条"; textSize = 15f; typeface = S.BOLD; setTextColor(Color.WHITE); gravity = Gravity.CENTER
            background = S.round(this@NavActivity, S.GREEN, 14f); setPadding(dp(14), dp(8), dp(14), dp(8))
            setOnClickListener {
                val ok = NaviBridge.acceptSuggest()
                if (!ok) Toast.makeText(this@NavActivity, "没能切换路线", Toast.LENGTH_SHORT).show()
            }
        }
        val no = TextView(this).apply {
            text = "不用"; textSize = 15f; setTextColor(S.SUB); gravity = Gravity.CENTER
            setPadding(dp(12), dp(8), dp(8), dp(8))
            setOnClickListener { NaviBridge.clearSuggest() }
        }
        suggestCard.addView(yes); suggestCard.addView(no)
        root.addView(suggestCard, FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM).apply {
            leftMargin = dp(12); rightMargin = dp(12); bottomMargin = dp(96)
        })
    }

    private fun styleOverview() {
        overviewBtn.text = if (overview) "跟随" else "全览"
        overviewBtn.setTextColor(if (overview) S.PINK else S.CYAN)
    }

    private fun styleMute() {
        muteBtn.text = if (muted) "静音" else "播报"
        muteBtn.setTextColor(if (muted) S.SUB else S.TEXT)
    }

    private fun toggleOverview() {
        overview = !overview
        try { if (overview) naviView.displayOverview() else naviView.recoverLockMode() } catch (_: Throwable) {}
        styleOverview()
    }

    private fun togglePause() {
        paused = !paused
        Refl.call(navi, if (paused) "pauseNavi" else "resumeNavi")
        pauseBtn?.text = if (paused) "继续" else "暂停"
        pauseBtn?.setTextColor(if (paused) S.GREEN else S.AMBER)
    }

    /** 模拟车速：40 → 60 → 100 → 150 km/h 循环 */
    private fun cycleEmuSpeed() {
        emuIdx = (emuIdx + 1) % emuSpeeds.size
        try { navi?.setEmulatorNaviSpeed(emuSpeeds[emuIdx]) } catch (_: Exception) {}
        emuSpeedBtn?.text = "${emuSpeeds[emuIdx]}"
        Toast.makeText(this, "模拟车速 ${emuSpeeds[emuIdx]} km/h", Toast.LENGTH_SHORT).show()
    }

    private fun toggleMute() {
        muted = !muted
        getSharedPreferences("motonav", Context.MODE_PRIVATE).edit().putBoolean("nav_muted", muted).apply()
        val n = navi
        NaviVoice.muted = muted
        NaviVoice.applyTo(n)
        styleMute()
        Toast.makeText(this, if (muted) "语音播报已关闭" else "语音播报已打开", Toast.LENGTH_SHORT).show()
    }

    private fun exitNav() {
        if (exited) return
        exited = true
        NaviBridge.exitNavi()
        finish()
    }

    // ================= 每 0.2 秒刷新 =================

    private var lastMirroredCross: Bitmap? = null
    private var lastMirroredCrossGen = -1L
    private var lastSnapAt = 0L
    private var cachedNaviTexture: android.view.TextureView? = null
    private var activityResumed = false

    private fun isBitmapNonBlank(bmp: Bitmap): Boolean {
        val w = bmp.width
        val h = bmp.height
        if (w < 8 || h < 8) return false
        var bright = 0
        for (gy in 1..4) {
            val y = h * gy / 5
            for (gx in 1..4) {
                val x = w * gx / 5
                val px = bmp.getPixel(x, y)
                val r = (px shr 16) and 0xFF
                val g = (px shr 8) and 0xFF
                val b = px and 0xFF
                if (r + g + b >= 36) {
                    bright++
                    if (bright >= 2) return true
                }
            }
        }
        return false
    }

    private fun findTextureView(v: View): android.view.TextureView? {
        if (v is android.view.TextureView && v.isAvailable && v.width >= 200 && v.height >= 200) return v
        if (v is android.view.ViewGroup) {
            for (i in 0 until v.childCount) {
                val r = findTextureView(v.getChildAt(i))
                if (r != null) return r
            }
        }
        return null
    }

    private fun mirrorCrossFromNaviView() {
        // 1. 普通路口放大图（showModeCross）：亮屏/锁屏均持续从 AMapNaviView 的 TextureView 裁剪镜像
        //    （onPause 期间保持 naviView GL 线程运行不暂停，确保锁屏装兜时新旧路口放大图均正常渲染；
        //    若个别机型锁屏偶发全黑帧，仅跳过该帧而不清空已有放大图，直到高德下发 hideModeCross 才清除）
        if (NaviBridge.modeCrossActive) {
            val tv = cachedNaviTexture?.takeIf { it.isAvailable && it.isAttachedToWindow }
                ?: findTextureView(naviView).also { cachedNaviTexture = it }
            if (tv != null && modeCrossRect.width() > 0 && modeCrossRect.height() > 0) {
                try {
                    val halfW = (tv.width / 2).coerceAtLeast(160)
                    val halfH = (tv.height / 2).coerceAtLeast(160)
                    val full = tv.getBitmap(halfW, halfH)
                    if (full != null) {
                        val sx = halfW.toFloat() / tv.width.toFloat()
                        val sy = halfH.toFloat() / tv.height.toFloat()
                        val x = (modeCrossRect.left * sx).toInt().coerceIn(0, full.width - 2)
                        val y = (modeCrossRect.top * sy).toInt().coerceIn(0, full.height - 2)
                        val w = (modeCrossRect.width() * sx).toInt().coerceIn(1, full.width - x)
                        val h = (modeCrossRect.height() * sy).toInt().coerceIn(1, full.height - y)
                        val crop = Bitmap.createBitmap(full, x, y, w, h)
                        full.recycle()
                        if (isBitmapNonBlank(crop)) {
                            Wifi3DDebug.mirrorHitCount++
                            val lockTag = if (activityResumed) "" else " [锁屏持续]"
                            Wifi3DDebug.lastModeCrossDetail = "TextureView实时裁剪 ${crop.width}x${crop.height} (rect=$modeCrossRect)$lockTag"
                            if (MapFeeder.useWifi3d()) Wifi3DStreamHost.setCrossImage(crop)
                        } else {
                            Wifi3DDebug.lastModeCrossDetail = "跳过单帧全黑画面（保留当前放大图）"
                        }
                        crop.recycle()
                        return
                    }
                } catch (e: Throwable) {
                    Wifi3DDebug.lastModeCrossDetail = "TextureView裁剪异常: ${e.message}"
                }
            } else {
                Wifi3DDebug.lastModeCrossDetail = "TextureView未就绪 tv=${tv != null}"
            }
        }

        // 2. 兜底扫描 ImageView（复杂实景路口图）
        var found: Bitmap? = null
        val now = SystemClock.elapsedRealtime()
        val takeSnap = now - lastSnapAt >= 2000L
        val snap = if (takeSnap) ArrayList<String>() else null
        fun scan(v: View) {
            if (v.visibility != View.VISIBLE) return
            if (snap != null && v !== naviView && v.width >= 150 && v.height >= 80 && snap.size < 10) {
                val extra = if (v is android.widget.ImageView) {
                    val d = v.drawable
                    val bmp = (d as? android.graphics.drawable.BitmapDrawable)?.bitmap
                    if (bmp != null) " bmp=${bmp.width}x${bmp.height}" else " drw=${d?.javaClass?.simpleName}"
                } else ""
                snap.add("${v.javaClass.simpleName}(${v.width}x${v.height}$extra)")
            }
            if (found == null && v is android.widget.ImageView) {
                val cls = v.javaClass.name.lowercase()
                val bmp = (v.drawable as? android.graphics.drawable.BitmapDrawable)?.bitmap
                if (bmp != null && !bmp.isRecycled && bmp.width >= 180 && bmp.height >= 120) {
                    val ratio = bmp.width.toFloat() / bmp.height.toFloat()
                    if (cls.contains("cross") || cls.contains("zoomin") || (ratio in 1.15f..2.6f && v.width >= 200)) {
                        found = bmp
                    }
                }
            }
            if (v is android.view.ViewGroup) {
                for (i in 0 until v.childCount) scan(v.getChildAt(i))
            }
        }
        try { scan(naviView) } catch (_: Exception) {}
        if (snap != null) {
            lastSnapAt = now
            Wifi3DDebug.lastNaviViewSnapshot = if (snap.isEmpty()) "无大尺寸子控件" else snap.joinToString(" | ")
        }
        // v47：用 generationId+尺寸判内容变化，SDK 复用同一 Bitmap 对象时也能更新
        val foundGen = found?.let { it.generationId.toLong() * 1_000_003L + it.width * 131L + it.height } ?: -1L
        if (foundGen != lastMirroredCrossGen) {
            lastMirroredCrossGen = foundGen
            lastMirroredCross = found
            if (found != null) {
                Wifi3DDebug.mirrorHitCount++
                Wifi3DDebug.logEvent("CROSS", "镜像命中 ${found!!.width}x${found!!.height}")
            }
            if (MapFeeder.useWifi3d()) Wifi3DStreamHost.setCrossImage(found)
        }
    }

    private val refresh = object : Runnable {
        override fun run() {
            // v47：后台不跑 UI 更新/视图树扫描（路口图镜像仍需后台，降频扫描）
            if (activityResumed) update()
            mirrorCrossFromNaviView()
            handler.postDelayed(this, if (activityResumed) 200 else 500)
        }
    }

    private fun update() {
        val B = NaviBridge
        val crossShowing = B.modeCrossActive || lastMirroredCross != null
        mapStatus.visibility = if (crossShowing) View.GONE else View.VISIBLE
        if (!crossShowing) {
            val wifiLine = if (WifiStreamLink.connected) "Wi-Fi 3D: 已连接 ${WifiStreamLink.sentFps}fps" else "Wi-Fi 3D: ${WifiStreamLink.status}"
            mapStatus.text = wifiLine + "\n" + if (emulate) "模拟导航 · 不记录轨迹" else RideRecorder.status()
        }
        if (crossShowing != crossLayoutShifted) {
            updateCrossViewportLayout()
        }
        // v4.9 更快路线提示
        if (B.uiSuggestMin > 0) {
            suggestText.text = "发现更快的路线，能省约 ${B.uiSuggestMin} 分钟"
            suggestCard.visibility = View.VISIBLE
        } else suggestCard.visibility = View.GONE
        // 到达
        if (B.uiArrived && !exited) {
            if (arrivedAt == 0L) { arrivedAt = SystemClock.elapsedRealtime(); arrivedCard.visibility = View.VISIBLE }
            else if (SystemClock.elapsedRealtime() - arrivedAt > 4000) { exitNav(); return }
        }
        if (B.uiHasInfo) {
            val dir = B.uiDir.ifEmpty { "S" }
            arrow.dir = dir
            arrow.angle = B.uiAngle
            val near = dir != "S" && B.uiDist in 0..100
            if (near != nearShown) {
                nearShown = near
                arrowBox.background = if (near) GradientDrawable(GradientDrawable.Orientation.LEFT_RIGHT,
                    intArrayOf(S.AMBER, Color.parseColor("#FF7A3D"))).apply { cornerRadius = S.dp(this@NavActivity, 18f) }
                else S.gradient(this, 18f)
            }
            val (num, unit) = S.distParts(B.uiDist)
            val sp = SpannableString("$num $unit")
            sp.setSpan(AbsoluteSizeSpan(dp(17)), num.length, sp.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            distText.text = sp
            roadText.text = when {
                dir == "A" -> "前方终点 · ${destName.ifBlank { "目的地" }}"
                dir == "S" && B.uiCurRoad.isNotBlank() -> "沿 ${B.uiCurRoad} 直行"
                B.uiNextRoad.isNotBlank() -> "进入 ${B.uiNextRoad}"
                else -> "前方路口"
            }
            remainText.text = "${S.distText(B.uiRemainM)} · ${S.durText(B.uiRemainS)}"
            val cal = Calendar.getInstance().apply { add(Calendar.SECOND, B.uiRemainS) }
            etaText.text = "%02d:%02d 到达".format(cal.get(Calendar.HOUR_OF_DAY), cal.get(Calendar.MINUTE)) +
                (if (B.uiLights > 0) " · ${B.uiLights}个红绿灯" else "") + (if (emulate) " · 模拟" else "")
        } else {
            distText.text = ""
            remainText.text = if (emulate) "模拟导航准备中…" else "等待定位…"
            etaText.text = destName
        }
        // 车道
        val lanes = B.uiLanes
        laneView.lanes = lanes
        laneBox.visibility = if (lanes.isNotEmpty()) View.VISIBLE else View.GONE
        // 车速 + 测速
        val sp = B.uiSpeed
        val lim = B.uiCamLimit
        val over = lim > 0 && sp > lim
        speedNum.text = if (sp >= 0) "$sp" else "--"
        speedNum.setTextColor(if (over) S.RED else S.TEXT)
        (speedBox.background as? GradientDrawable)?.setStroke(dp(2), if (over) S.RED else S.STROKE)
        val ld = B.uiLightDist
        if (ld >= 0) { lightChip.visibility = View.VISIBLE; lightChip.text = "红绿灯\n${(ld + 5) / 10 * 10}米" }
        else lightChip.visibility = View.GONE
        if (lim > 0) {
            camBox.visibility = View.VISIBLE
            camSign.text = "$lim"
            camSign.textSize = if (lim >= 100) 17f else 20f
            camDist.text = "${(B.uiCamDist + 5) / 10 * 10}米"
        } else camBox.visibility = View.GONE
    }

    // ================= 生命周期 =================

    override fun onResume() { super.onResume(); activityResumed = true; naviView.onResume() }
    override fun onPause() {
        activityResumed = false
        super.onPause()
        // 导航进行中锁屏/切后台不暂停 naviView，保持 TextureMapView 离屏 SurfaceTexture 持续绘制路口放大图给圆屏
        if (exited || isFinishing) naviView.onPause()
    }
    override fun onSaveInstanceState(outState: Bundle) { super.onSaveInstanceState(outState); naviView.onSaveInstanceState(outState) }
    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        if (isFinishing && !exited) { exited = true; NaviBridge.exitNavi() }
        naviView.onDestroy()
        super.onDestroy()
    }
}
