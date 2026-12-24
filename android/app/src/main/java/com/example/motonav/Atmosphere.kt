package com.example.motonav

import android.content.Context
import android.content.SharedPreferences
import android.icu.util.ChineseCalendar
import android.location.LocationManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.util.Calendar
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * v48 皮肤氛围 MVP（同步 iOS 语义）：节日挂件/粒子 + 天气粒子覆盖，下发 `#ATMO,<particle>,<density>,<hang>,<fest>`。
 * 粒子 0无1雨2雪3花瓣4星尘5金粉6雾7落叶8彩带9柳竹叶10桂花；
 * 挂件 0无1灯笼对6彩带弧7灯笼+月8双松雪9柳枝10粽子11月桂12双星红弧；
 * fest 0标准1春节2元宵3清明4端午5中秋6国庆7圣诞8元旦。
 * 合成优先级：锁定全零 > 节日挂件+车标保留、天气粒子覆盖 > 节日粒子。
 * 同值去重（与 iOS 差异可接受，避免固件反复写 NVS）；重连 resendAll / 设置变更强制下发。
 */
object Atmosphere {
    val festLabels = arrayOf("标准", "春节", "元宵", "清明", "端午", "中秋", "国庆", "圣诞", "元旦")
    val wxManualLabels = arrayOf("无", "雨", "雪", "雾", "星尘")
    private val particleLabels = arrayOf("无", "雨", "雪", "花瓣", "星尘", "金粉", "雾", "落叶", "彩带", "柳竹叶", "桂花")

    // 节日 -> (粒子, 基础密度, 挂件)，下标 = fest
    private val festTable = arrayOf(
        Triple(0, 0, 0),    // 0 标准
        Triple(5, 50, 1),   // 1 春节 金粉+灯笼对
        Triple(5, 35, 7),   // 2 元宵 金粉+灯笼月
        Triple(9, 40, 9),   // 3 清明 柳竹叶+柳枝
        Triple(9, 35, 10),  // 4 端午 柳竹叶+粽子
        Triple(10, 45, 11), // 5 中秋 桂花+月桂
        Triple(5, 40, 12),  // 6 国庆 金粉+双星红弧
        Triple(2, 55, 8),   // 7 圣诞 雪+双松雪
        Triple(8, 55, 6)    // 8 元旦 彩带+彩带弧
    )
    // 手动天气 -> (粒子, 基础密度)，下标 = atmo_wx_manual
    private val wxManualTable = arrayOf(
        0 to 0, 1 to 55, 2 to 55, 6 to 60, 4 to 40
    )

    private var prefs: SharedPreferences? = null
    private var appCtx: Context? = null
    private val main = Handler(Looper.getMainLooper())

    @Volatile var festMode = 0; private set       // 0自动 1手动 2关
    @Volatile var festManual = 0; private set     // 0-8
    @Volatile var wxMode = 0; private set         // 0自动 1手动 2关
    @Volatile var wxManual = 0; private set       // 0-4
    @Volatile var strength = 1; private set       // 0轻 1标准 2浓
    @Volatile var lock = false; private set

    @Volatile private var lastSent: String? = null
    @Volatile private var lastWifiSent: String? = null
    @Volatile var currentDesc = "标准"
        private set

    fun load(context: Context) {
        if (prefs != null) return
        appCtx = context.applicationContext
        val sp = appCtx!!.getSharedPreferences("motonav", Context.MODE_PRIVATE)
        prefs = sp
        festMode = sp.getInt("atmo_fest_mode", 0).coerceIn(0, 2)
        festManual = sp.getInt("atmo_fest_manual", 0).coerceIn(0, 8)
        wxMode = sp.getInt("atmo_wx_mode", 0).coerceIn(0, 2)
        wxManual = sp.getInt("atmo_wx_manual", 0).coerceIn(0, 4)
        // atmo_strength 默认 1（标准）：键不存在时 getInt 默认值即 1，注意不要误判为 0=轻
        strength = if (sp.contains("atmo_strength")) sp.getInt("atmo_strength", 1).coerceIn(0, 2) else 1
        lock = sp.getBoolean("atmo_lock", false)
        main.removeCallbacks(tick)
        main.postDelayed(tick, 60_000L)
    }

    private fun save(key: String, value: Int) { prefs?.edit()?.putInt(key, value)?.apply() }

    fun setFestMode(v: Int) { festMode = v.coerceIn(0, 2); save("atmo_fest_mode", festMode); sync(force = true) }
    fun setFestManual(v: Int) { festManual = v.coerceIn(0, 8); save("atmo_fest_manual", festManual); sync(force = true) }
    fun setWxMode(v: Int) { wxMode = v.coerceIn(0, 2); save("atmo_wx_mode", wxMode); sync(force = true) }
    fun setWxManual(v: Int) { wxManual = v.coerceIn(0, 4); save("atmo_wx_manual", wxManual); sync(force = true) }
    fun setStrength(v: Int) { strength = v.coerceIn(0, 2); save("atmo_strength", strength); sync(force = true) }
    fun setLock(on: Boolean) {
        lock = on
        prefs?.edit()?.putBoolean("atmo_lock", on)?.apply()
        sync(force = true)
    }

    /** 每分钟重算（跨零点节日切换 / 天气快照过期回退）+ 导航中天气静默刷新检查。 */
    private val tick = object : Runnable {
        override fun run() {
            maybeRefreshWeather()
            sync()
            main.postDelayed(this, 60_000L)
        }
    }

    /** 节日判定：公历先，再农历非闰月；除夕（明天正月初一）算春节。 */
    fun festOfToday(now: Calendar = Calendar.getInstance()): Int {
        val month = now.get(Calendar.MONTH) + 1
        val day = now.get(Calendar.DAY_OF_MONTH)
        when {
            month == 1 && day == 1 -> return 8                 // 元旦
            month == 10 && day in 1..7 -> return 6             // 国庆
            month == 12 && day in 24..26 -> return 7           // 圣诞
            month == 4 && day in 4..6 -> return 3              // 清明
        }
        fun lunar(cal: Calendar): Triple<Int, Int, Boolean> {
            val cc = ChineseCalendar()
            cc.timeInMillis = cal.timeInMillis
            return Triple(
                cc.get(ChineseCalendar.MONTH) + 1,
                cc.get(ChineseCalendar.DAY_OF_MONTH),
                cc.get(ChineseCalendar.IS_LEAP_MONTH) != 0
            )
        }
        val (lm, ld, leap) = lunar(now)
        if (!leap) {
            when {
                lm == 1 && ld in 1..6 -> return 1              // 春节
                lm == 1 && ld == 15 -> return 2                // 元宵
                lm == 5 && ld == 5 -> return 4                 // 端午
                lm == 8 && ld == 15 -> return 5                // 中秋
            }
        }
        val tomorrow = (now.clone() as Calendar).apply { add(Calendar.DAY_OF_YEAR, 1) }
        val (tm, td, tLeap) = lunar(tomorrow)
        if (!tLeap && tm == 1 && td == 1) return 1             // 除夕
        return 0
    }

    private fun resolveFest(): Int = when (festMode) {
        1 -> festManual
        2 -> 0
        else -> festOfToday()
    }

    /** 自动天气粒子：返回 (粒子, 基础密度) 或 null（不覆盖）。icon 为 Weather.iconOf 0-11。 */
    private fun autoWeatherParticle(): Pair<Int, Int>? {
        val snap = Weather.snapshot() ?: return null
        val ageS = (SystemClock.elapsedRealtime() - snap.atElapsed) / 1000
        if (ageS >= 1800) return null
        val target = targetPosition()
        if (target != null && distM(snap.lat, snap.lng, target[0], target[1]) > 50_000.0) return null
        var base = when (snap.icon) {
            3 -> 1 to if (snap.rainSum > 200) 65 else 45       // 雨（分钟降水柱和>200 加强）
            4 -> 1 to 90                                       // 大雨/暴雨
            5 -> 1 to 70                                       // 雷雨
            6, 8 -> 2 to 60                                    // 雪/雨夹雪/冰雹
            7 -> 6 to if (snap.aqi >= 150) 80 else 60          // 雾/霾
            9 -> 7 to 50                                       // 沙尘 -> 落叶
            10 -> 4 to 35                                      // 晴夜 -> 星尘
            else -> return null                                // 0,1,2,11 不覆盖
        }
        if (snap.warningLevel >= 3) base = base.first to base.second + 15
        return base
    }

    /** 合成当前氛围：(粒子, 密度, 挂件, fest)。 */
    fun compose(): IntArray {
        if (lock) return intArrayOf(0, 0, 0, 0)
        val fest = resolveFest()
        val (festParticle, festDensity, hang) = festTable[fest]
        var particle = festParticle
        var baseDensity = festDensity
        val wx: Pair<Int, Int>? = when (wxMode) {
            1 -> wxManualTable[wxManual].takeIf { it.first != 0 }
            2 -> null
            else -> autoWeatherParticle()
        }
        if (wx != null) { particle = wx.first; baseDensity = wx.second }
        val coef = when (strength) { 0 -> 0.6; 2 -> 1.4; else -> 1.0 }
        val density = if (particle == 0) 0 else (baseDensity * coef).roundToInt().coerceIn(5, 100)
        return intArrayOf(particle, density, hang, fest)
    }

    fun sync(force: Boolean = false) {
        val c = compose()
        val msg = "#ATMO,${c[0]},${c[1]},${c[2]},${c[3]}"
        currentDesc = when {
            lock -> "已锁定（标准画面）"
            c[3] == 0 && c[0] == 0 -> "标准"
            else -> buildString {
                append(festLabels[c[3]])
                if (c[0] != 0) append(" · ${particleLabels[c[0]]} ${c[1]}")
            }
        }
        if (force || msg != lastSent) {
            lastSent = msg
            BleLink.send(msg)   // 进 lastState 回放；Wi-Fi 暂停期只更新回放缓存
        }
        // Wi-Fi 推流期双发（固件白名单含 #ATMO,）；推流后启动时靠 lastWifiSent 差异补发
        if (WifiStreamLink.isRunning && WifiStreamLink.connected && (force || msg != lastWifiSent)) {
            lastWifiSent = msg
            WifiStreamLink.sendCommand(msg)
        }
    }

    fun summary(): String = "当前氛围：$currentDesc"

    // ================= 位置与天气静默刷新 =================

    /** 目标位置 [lat,lng]：优先导航/模拟位置（Google/Web 模拟、国内导航），其次真实定位。 */
    fun targetPosition(): DoubleArray? {
        if (GoogleOverseasGuide.active && GoogleOverseasGuide.lat.isFinite() && GoogleOverseasGuide.lng.isFinite())
            return doubleArrayOf(GoogleOverseasGuide.lat, GoogleOverseasGuide.lng)
        if (WebMotorGuide.active && WebMotorGuide.lat.isFinite() && WebMotorGuide.lng.isFinite())
            return doubleArrayOf(WebMotorGuide.lat, WebMotorGuide.lng)
        NaviBridge.currentPosition()?.let { return it }
        return realPosition()
    }

    /** 目标坐标是否为高德 GCJ-02（国内导航）；Google/Web/真实定位为 WGS-84。 */
    private fun targetIsAmap(): Boolean =
        !GoogleOverseasGuide.active && !WebMotorGuide.active && NaviBridge.currentPosition() != null

    private fun realPosition(): DoubleArray? {
        val c = appCtx ?: return null
        return try {
            val lm = c.getSystemService(Context.LOCATION_SERVICE) as LocationManager
            @Suppress("MissingPermission")
            val loc = lm.getProviders(true).mapNotNull { lm.getLastKnownLocation(it) }
                .maxByOrNull { it.time }
            if (loc != null && loc.latitude.isFinite() && loc.longitude.isFinite() &&
                !(loc.latitude == 0.0 && loc.longitude == 0.0)
            ) doubleArrayOf(loc.latitude, loc.longitude) else null
        } catch (_: Exception) { null }
    }

    private fun anyEngineActive(): Boolean =
        NaviBridge.navActive || NaviBridge.cruising || GoogleOverseasGuide.active || WebMotorGuide.active

    /**
     * 导航中静默刷新：任一引擎 active 时每 60s 检查（tick 调用），
     * 距上次查询 >=600s 或目标位置距上次查询坐标 >25km 时重查（不推天气页）。
     */
    private fun maybeRefreshWeather() {
        if (wxMode != 0 || lock) return
        if (!anyEngineActive()) return
        val target = targetPosition() ?: return
        val snap = Weather.snapshot()
        val now = SystemClock.elapsedRealtime()
        val stale = snap == null || now - snap.atElapsed >= 600_000L
        val moved = snap != null && distM(snap.lat, snap.lng, target[0], target[1]) > 25_000.0
        if (stale || moved) Weather.refreshSilent(target[0], target[1], targetIsAmap())
    }

    private fun distM(lat1: Double, lng1: Double, lat2: Double, lng2: Double): Double {
        val dLat = Math.toRadians(lat2 - lat1)
        val dLng = Math.toRadians(lng2 - lng1)
        val a = sin(dLat / 2) * sin(dLat / 2) +
            cos(Math.toRadians(lat1)) * cos(Math.toRadians(lat2)) * sin(dLng / 2) * sin(dLng / 2)
        return 2 * 6_371_000.0 * asin(sqrt(a).coerceAtMost(1.0))
    }
}
