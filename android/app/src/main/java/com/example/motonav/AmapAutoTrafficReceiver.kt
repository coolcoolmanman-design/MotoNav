package com.example.motonav

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import org.json.JSONArray

/**
 * Route 1 AMap Auto (com.autonavi.amapauto) integration (v20):
 * 1. Auto-wakes AMap Auto silently in the background (with automatic 10031 backgrounding &
 *    foreground return to MotoNav on cold start) so the rider ONLY ever opens MotoNav 1 app!
 * 2. Supports BOTH:
 *    - Cruise Multi-Light Mode (default, for broadcast-patched AMap Auto): keeps AMap Auto muted
 *      in Cruise/Electronic-Dog mode so KEY_TYPE=60073 emits `lightsData` JSON array containing
 *      ALL signalized directions simultaneously (Left / Straight / Right)!
 *    - Destination Sync Mode (compatible with official stock AMap Auto): syncs destination via
 *      KEY_TYPE=10038 and parses `trafficLightStatus` (1=Red, 4=Green, -1/2/3=Yellow) +
 *      `redLightCountDownSeconds` accurately without forcing everything to Red!
 * 3. Uses per-direction monotonic deadline clocks so packet jitter never jumps seconds and
 *    waiting stationary (0 km/h) at a red light keeps counting down smoothly without freezing.
 */
object AmapAutoTrafficReceiver {
    private val KNOWN_AMAP_PKGS = listOf(
        "com.autonavi.amapauto",
        "com.autonavi.amapautp",        // 星月轨全透明版 / 共存版车机高德包名
        "com.autonavi.amapauto.lite"
    )
    @Volatile private var detectedPkg: String? = null
    private const val ACTION_SEND = "AUTONAVI_STANDARD_BROADCAST_SEND"
    private const val ACTION_RECV = "AUTONAVI_STANDARD_BROADCAST_RECV"
    private const val ACTION_HOUGE_LIGHT = "com.houge.light.LIGHT_DISTANCE_UPDATE"
    private const val PREFS_NAME = "motonav"
    private const val KEY_LINK_MODE = "amap_auto_link_mode"
    private const val KEY_LINK_MODE_V29_MIGRATED = "amap_auto_link_mode_v29"
    private const val KEY_COLOR_SCHEME = "amap_auto_lights_scheme"
    private const val KEY_DETECTED_SCHEME = "amap_auto_detected_scheme"   // v47：持久化已检测编码方案

    const val LINK_CRUISE_MULTI = 0   // 巡航全向多灯（仅配合带 lightsData 巡航广播补丁的车机高德）
    const val LINK_SYNC_NAVI = 1      // 同步终点导航（推荐：适配星月轨 V9.5 及官方高德车机版实时 60073 读秒）
    const val LINK_OFF = 2            // 关闭车机联动

    val LINK_MODE_NAMES = listOf(
        "巡航全向多灯（仅配合巡航广播补丁版车机高德）",
        "同步终点导航（推荐 · 适配星月轨 V9.5 实时红绿黄读秒）",
        "关闭高德车机版联动"
    )

    const val SCHEME_AUTO = 0         // 自动识别 lightsData 灯色编码
    const val SCHEME_COMMUNITY = 1    // 社区通用巡航广播版 (0=红, 1=绿, 2=黄)
    const val SCHEME_PATCH95 = 2      // 9.5 CameraLightInteract 补丁版 (1=红, 4=绿, -1=黄)

    val SCHEME_NAMES = listOf(
        "自动识别（兼容社区巡航广播版 & 9.5补丁版）",
        "社区通用巡航广播版（0=红, 1=绿, 2=黄）",
        "9.5 内部灯组补丁版（1=红, 4=绿, -1=黄）"
    )

    const val DIR_LEFT = 0
    const val DIR_STRAIGHT = 1
    const val DIR_RIGHT = 2

    data class DirLight(
        val dir: Int,         // 0=LEFT, 1=STRAIGHT, 2=RIGHT
        val color: Int,       // 0=none/grey, 1=red, 2=green, 3=yellow
        val seconds: Int      // 0=dot, >0=live countdown
    )

    data class LightCountdown(
        val color: Int,       // 0=none, 1=red, 2=green, 3=yellow
        val seconds: Int,     // >0 valid countdown
        val updatedAt: Long
    )

    private class PhaseClock {
        var color: Int = 0
        var deadlineMs: Long = 0L
        var seenAtMs: Long = 0L
        var active: Boolean = false

        fun update(newColor: Int, seconds: Int, now: Long) {
            if (newColor !in 1..3 || seconds <= 0) {
                clear()
                return
            }
            val candidate = now + seconds * 1000L
            val samePhase = active && color == newColor && (now - seenAtMs) < 6_500L
            if (!samePhase || kotlin.math.abs(candidate - deadlineMs) > 1_850L) {
                deadlineMs = candidate
            }
            color = newColor
            seenAtMs = now
            active = true
        }

        fun remainingSec(now: Long, isStationary: Boolean): Int {
            if (!active) return 0
            // 行驶中超过 6.5s 未收到新包自动过期（已过路口）；停车等红灯时允许按单调截止时间平滑倒数最长 50s 不冻结
            val maxSilenceMs = if (isStationary) 50_000L else 6_500L
            if (now - seenAtMs > maxSilenceMs) return 0
            val remMs = deadlineMs - now
            return if (remMs > 150L) ((remMs + 850L) / 1000L).toInt() else 0
        }

        fun clear() {
            active = false
            color = 0
            deadlineMs = 0L
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val singleClock = PhaseClock()
    private val cruiseClocks = arrayOf(PhaseClock(), PhaseClock(), PhaseClock()) // LEFT, STRAIGHT, RIGHT
    private val navDirClocks = arrayOf(PhaseClock(), PhaseClock(), PhaseClock())
    @Volatile private var hasCruiseSnapshot = false
    @Volatile private var detectedJsonScheme = 0 // 0=unknown, 1=0红1绿, 2=1红4绿
    @Volatile private var lastBroadcastAt = 0L
    @Volatile private var lastColdWakeAt = -60_000L

    @Volatile var linkMode: Int = LINK_SYNC_NAVI
        private set
    @Volatile var colorScheme: Int = SCHEME_AUTO
        private set

    @Volatile var previewMode: Int = 0   // 0=off, 1=multi-light preview, 2=single-light preview
    @Volatile private var previewUntilMs = 0L
    @Volatile private var appCtxRef: Context? = null
    // v47 冷唤醒会话 token：syncStartNav 递增、syncStopNav 递增失效，延迟任务执行前复查
    @Volatile private var syncGen = 0
    @Volatile private var lastPkgCheckAt = 0L
    @Volatile var lastDebug: String = ""
        private set
    @Volatile var last60073Valid: String = "尚未收到非0读秒"
        private set

    fun cyclePreviewMode(): Int {
        previewMode = (previewMode + 1) % 3
        // v47：预览 60 秒自动过期，避免忘关后真实导航显示假灯
        previewUntilMs = if (previewMode == 0) 0L else SystemClock.elapsedRealtime() + 60_000L
        return previewMode
    }

    private fun previewActive(mode: Int): Boolean {
        if (previewMode != mode) return false
        if (SystemClock.elapsedRealtime() > previewUntilMs) { previewMode = 0; return false }
        // v47：已有真实读秒时预览不覆盖真实数据
        val now = SystemClock.elapsedRealtime()
        val realFresh = singleClock.remainingSec(now, true) > 0 ||
            cruiseClocks.any { it.remainingSec(now, true) > 0 }
        return !realFresh
    }

    fun setLinkMode(context: Context, mode: Int) {
        val m = mode.coerceIn(0, 2)
        linkMode = m
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit().putInt(KEY_LINK_MODE, m).apply()
        if (m == LINK_OFF) {
            // v47：关联动立即清时钟/预览/冷唤醒待办，读秒不再显示
            syncGen++
            previewMode = 0
            clearAllLights()
            IphoneLightRelay.sendClear()
        }
    }

    fun setColorScheme(context: Context, scheme: Int) {
        val s = scheme.coerceIn(0, 2)
        colorScheme = s
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit().putInt(KEY_COLOR_SCHEME, s).apply()
    }

    /** 车辆完成路口转向进入下一路段时立即清空上一路口残留倒计时。 */
    @Synchronized
    fun onStepChanged() {
        singleClock.clear()
        navDirClocks.forEach { it.clear() }
        // 巡航多灯若超过 2.2s 未刷新也一并清理，防止刚转过弯残留旧路口秒数
        val now = SystemClock.elapsedRealtime()
        for (c in cruiseClocks) {
            if (now - c.seenAtMs > 2_200L) c.clear()
        }
    }

    @Synchronized
    fun clearAllLights() {
        singleClock.clear()
        cruiseClocks.forEach { it.clear() }
        navDirClocks.forEach { it.clear() }
        hasCruiseSnapshot = false
    }

    private var registered = false
    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val extras = intent?.extras ?: return
            val now = SystemClock.elapsedRealtime()
            lastBroadcastAt = now
            // v47：联动 OFF 时不摄入读秒（广播为 exported，任意 App 可伪造；
            // 未装高德车机版时也忽略，降低伪造面）
            if (linkMode == LINK_OFF) return
            val ctx = context?.applicationContext ?: appCtxRef
            if (ctx != null && detectedPkg == null &&
                now - lastPkgCheckAt > 30_000L) {
                lastPkgCheckAt = now
                if (resolveAmapAutoPackage(ctx) == null) return
            } else if (ctx != null && detectedPkg == null && lastPkgCheckAt != 0L) {
                return   // 30s 内已确认未装车机版，忽略伪造广播
            }

            if (intent.action == ACTION_HOUGE_LIGHT) {
                handleHougeLight(extras, now)
                return
            }

            val keyType = extras.getInt("KEY_TYPE", -1)

            if (keyType == 60073) {
                handle60073(extras, now)
            }

            if (keyType != -1) {
                val summary = extras.keySet().sorted().filter { it != "KEY_TYPE" }.take(10)
                    .joinToString(", ") { k -> "$k=${extras.get(k)}" }.take(200)
                lastDebug = "BC KEY_TYPE=$keyType $summary"
                Wifi3DDebug.recordBroadcast(keyType, summary)
            }
        }
    }

    /**
     * v23：直接兼容「星月轨全透明版 V9.5.0.600066」内置 hougeLight (liblight.so) 广播：
     * Action: com.houge.light.LIGHT_DISTANCE_UPDATE
     * Extras: light_status (1=红, 2=绿, 3=黄, 4=黄闪), light_dir (0/2=直行, 1=左转, 3=右转, 4=掉头),
     *         light_countdown (秒), light_dist (米)
     */
    @Synchronized
    private fun handleHougeLight(extras: Bundle, now: Long) {
        val rawStatus = firstSignedInt(extras, "light_status", "EXTRA_LIGHT_STATUS")
        val rawDir = firstSignedInt(extras, "light_dir", "EXTRA_LIGHT_DIR")
        val sec = firstPositiveInt(extras, "light_countdown", "EXTRA_LIGHT_COUNTDOWN")
        val dist = firstSignedInt(extras, "light_dist", "EXTRA_LIGHT_DIST")

        val col = when (rawStatus) {
            1 -> 1          // 红灯
            2 -> 2          // 绿灯
            3, 4 -> 3       // 黄灯 / 黄闪
            else -> 0
        }
        val slot = when (rawDir) {
            1, 4 -> DIR_LEFT
            3 -> DIR_RIGHT
            0, 2 -> DIR_STRAIGHT
            else -> DIR_STRAIGHT
        }
        val summary = "dir=$rawDir(${dirTag(slot)}) st=$rawStatus(${colorTag(col)}) sec=${sec}s dist=${dist}m"
        lastDebug = "HOUGE $summary"
        Wifi3DDebug.recordBroadcast(60074, "hougeLight $summary")

        if (col in 1..3 && sec > 0) {
            cruiseClocks[slot].update(col, sec, now)
            hasCruiseSnapshot = true
            singleClock.update(col, sec, now)
            last60073Valid = "星月轨多灯 $summary"
            Wifi3DDebug.logEvent("LIGHT", "houge $summary")
            relayActiveMultiLights(now)
        } else if (rawStatus == 0 && sec <= 0) {
            cruiseClocks[slot].clear()
            relayActiveMultiLights(now)
        }
    }

    @Synchronized
    private fun handle60073(extras: Bundle, now: Long) {
        // 1. 显式清空信号灯标志
        val clearFlag = extras.getBoolean("clearLights", false) ||
            extras.getBoolean("EXTRA_CLEAR_LIGHTS", false) ||
            (extras.containsKey("lightsCount") && firstSignedInt(extras, "lightsCount") == 0)
        val lightsJson = extras.getString("lightsData")?.trim()

        if (clearFlag || lightsJson == "[]") {
            clearAllLights()
            IphoneLightRelay.sendClear()
            last60073Valid = "路口已通过/清空信号灯"
            Wifi3DDebug.logEvent("LIGHT", "60073 clear")
            return
        }

        // 2. 优先解析巡航广播版 `lightsData` 多向灯组 JSON 数组（左转 / 直行 / 右转同时显示！）
        if (!lightsJson.isNullOrEmpty() && lightsJson.startsWith("[")) {
            try {
                val arr = JSONArray(lightsJson)
                if (arr.length() == 0) {
                    clearAllLights()
                    IphoneLightRelay.sendClear()
                    return
                }
                // 自动探测灯色编码：含 4 或 -1 为 9.5 补丁编码(1红/4绿/-1黄)；含 0 或 2 为社区巡航编码(0红/1绿/2黄)
                var hasAmbiguousOne = false
                for (i in 0 until arr.length()) {
                    val st = arr.optJSONObject(i)?.optInt("status", -999) ?: -999
                    if (st == 1) hasAmbiguousOne = true
                    if (st == 4 || st == -1) {
                        if (detectedJsonScheme != SCHEME_PATCH95) {
                            detectedJsonScheme = SCHEME_PATCH95
                            appCtxRef?.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                                ?.edit()?.putInt(KEY_DETECTED_SCHEME, SCHEME_PATCH95)?.apply()
                        }
                        break
                    } else if (st == 0 || st == 2) {
                        if (detectedJsonScheme != SCHEME_COMMUNITY) {
                            detectedJsonScheme = SCHEME_COMMUNITY
                            appCtxRef?.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                                ?.edit()?.putInt(KEY_DETECTED_SCHEME, SCHEME_COMMUNITY)?.apply()
                        }
                    }
                }
                // v47 安全修复：auto 且方案未知时 status=1 无法区分红(Patch95)/绿(社区)，
                // 抑制整包显示直到出现可判定的状态码，绝不把红灯默认显示成绿灯
                if (colorScheme == SCHEME_AUTO && detectedJsonScheme !in 1..2 && hasAmbiguousOne) {
                    cruiseClocks.forEach { it.clear() }
                    hasCruiseSnapshot = false
                    last60073Valid = "读秒编码方案未判定，暂抑制显示（防红绿误判）"
                    Wifi3DDebug.logEvent("LIGHT", "60073 scheme unknown, status=1 ambiguous -> suppressed")
                    return
                }
                val activeScheme = when {
                    colorScheme in 1..2 -> colorScheme
                    detectedJsonScheme in 1..2 -> detectedJsonScheme
                    else -> SCHEME_COMMUNITY
                }

                val seenDirs = BooleanArray(3)
                val logParts = ArrayList<String>()
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val rawSt = o.optInt("status", -999)
                    val sec = o.optInt("countdown", o.optInt("countDown", o.optInt("seconds", 0)))
                    val rawDir = o.optInt("dir", 2)
                    val slot = when (rawDir) {
                        1 -> DIR_LEFT
                        2 -> DIR_STRAIGHT
                        3 -> DIR_RIGHT
                        4 -> if (!seenDirs[DIR_LEFT]) DIR_LEFT else -1 // 掉头归入左转槽
                        else -> -1
                    }
                    if (slot !in 0..2) continue
                    val mappedCol = mapJsonLightColor(rawSt, activeScheme)
                    if (mappedCol in 1..3 && sec in 1..299) {
                        cruiseClocks[slot].update(mappedCol, sec, now)
                        seenDirs[slot] = true
                        logParts.add("${dirTag(slot)}:${colorTag(mappedCol)}${sec}s")
                    }
                }
                for (d in 0..2) {
                    if (!seenDirs[d]) cruiseClocks[d].clear()
                }
                hasCruiseSnapshot = seenDirs.any { it }
                if (hasCruiseSnapshot) {
                    // 同步主单灯兜底（优先直行，其次左转/右转）
                    val primarySlot = listOf(DIR_STRAIGHT, DIR_LEFT, DIR_RIGHT).firstOrNull { seenDirs[it] } ?: DIR_STRAIGHT
                    val pc = cruiseClocks[primarySlot]
                    singleClock.update(pc.color, pc.remainingSec(now, true), now)
                    last60073Valid = "多灯(方案$activeScheme) " + logParts.joinToString(" ")
                    Wifi3DDebug.logEvent("LIGHT", "60073 $last60073Valid")
                    relayActiveMultiLights(now)
                }
                return
            } catch (e: Exception) {
                Wifi3DDebug.logEvent("LIGHT_ERR", "lightsData解析失败: ${e.message}")
            }
        }

        // 3. 标准单向 60073 广播字段解析（修复 redLightCountDownSeconds 绿灯/黄灯全被判成红灯的 Bug！）
        val rawState = firstSignedInt(extras, "trafficLightStatus", "lightState", "status", "lightColor", "trafficLightColor")
        val redFieldSec = firstPositiveInt(extras, "redLightCountDownSeconds", "redCountDown", "redLightTime")
        val greenFieldSec = firstPositiveInt(extras, "greenLightLastSecond", "greenLightCountDownSeconds", "greenCountDown", "greenLightTime")
        val yellowFieldSec = firstPositiveInt(extras, "yellowLightCountDownSeconds", "yellowCountDown")
        val genericSec = firstPositiveInt(extras, "countDown", "countdownSeconds", "trafficLightCountdown", "lightWaitTime", "lightCountDown")
        val rawDir = firstSignedInt(extras, "dir", "lightDir", "direction")
        val waitRound = firstSignedInt(extras, "waitRound").coerceAtLeast(0)

        // 高德车机版 60073 无论红灯还是绿灯，读秒都放在 redLightCountDownSeconds 中，必须先按 trafficLightStatus 判灯色！
        val sec = listOf(redFieldSec, greenFieldSec, yellowFieldSec, genericSec).firstOrNull { it > 0 } ?: 0
        if (sec <= 0) {
            if (rawState == -1 || rawState == 0) {
                singleClock.clear()
                navDirClocks.forEach { it.clear() }
                IphoneLightRelay.sendClear()
            }
            return
        }

        val resolvedColor = when (rawState) {
            4 -> 2                           // 高德车机版标准：4 = 绿灯！
            1 -> 1                           // 高德车机版标准：1 = 红灯！
            -1, 2, 3 -> {                    // 高德车机版标准：-1 (或部分桥接 2/3) = 黄灯
                if (rawState == 2 && greenFieldSec > 0 && redFieldSec <= 0) 2 else 3
            }
            else -> when {                   // 未提供 trafficLightStatus 时按专属秒数字段区分
                greenFieldSec > 0 && redFieldSec <= 0 -> 2
                yellowFieldSec > 0 && redFieldSec <= 0 -> 3
                else -> 1
            }
        }

        singleClock.update(resolvedColor, sec, now)
        val mappedDir = when (rawDir) {
            1, 3 -> DIR_LEFT
            2 -> DIR_RIGHT
            4 -> DIR_STRAIGHT
            else -> -1
        }
        if (mappedDir in 0..2) {
            navDirClocks[mappedDir].update(resolvedColor, sec, now)
        }
        last60073Valid = "单灯 dir=$rawDir status=$rawState -> ${colorTag(resolvedColor)}${sec}s wait=$waitRound"
        Wifi3DDebug.logEvent("LIGHT", "60073 $last60073Valid")
        IphoneLightRelay.sendSingle(resolvedColor, sec, mappedDir)
    }

    private fun relayActiveMultiLights(now: Long) {
        if (!IphoneLightRelay.enabled) return
        val list = listOf(DIR_LEFT, DIR_STRAIGHT, DIR_RIGHT).mapNotNull { slot ->
            val c = cruiseClocks[slot]
            val rem = c.remainingSec(now, true)
            if (rem > 0 && c.color in 1..3) DirLight(slot, c.color, rem) else null
        }
        IphoneLightRelay.sendMulti(list)
    }

    private fun mapJsonLightColor(rawStatus: Int, scheme: Int): Int = when (scheme) {
        SCHEME_PATCH95 -> when (rawStatus) {
            1 -> 1          // 红
            4 -> 2          // 绿
            -1, 2, 3 -> 3   // 黄
            else -> 0
        }
        else -> when (rawStatus) {
            0 -> 1          // 社区巡航广播版：0 = 红灯
            1, 4 -> 2       // 社区巡航广播版：1 = 绿灯（兼容 4 = 绿灯）
            2, 3, -1 -> 3   // 社区巡航广播版：2 = 黄灯
            else -> 0
        }
    }

    private fun dirTag(slot: Int): String = when (slot) {
        DIR_LEFT -> "左"
        DIR_RIGHT -> "右"
        else -> "直"
    }

    private fun colorTag(col: Int): String = when (col) {
        1 -> "红"
        2 -> "绿"
        3 -> "黄"
        else -> "灰"
    }

    /** Called by AmapScreenReader when it reads a single red/green/yellow countdown from AMap UI. */
    @Synchronized
    fun updateFromAccessibility(color: Int, seconds: Int) {
        if (linkMode == LINK_OFF) return
        if (color !in 1..3 || seconds !in 1..299) return
        singleClock.update(color, seconds, SystemClock.elapsedRealtime())
        lastDebug = "ACC color=$color sec=$seconds"
    }

    /** Called by AmapScreenReader when it reads multi-direction countdowns from AMap UI. */
    @Synchronized
    fun updateMultiFromAccessibility(lights: List<DirLight>) {
        if (linkMode == LINK_OFF) return
        if (lights.isEmpty()) return
        val now = SystemClock.elapsedRealtime()
        val seen = BooleanArray(3)
        for (l in lights) {
            if (l.dir in 0..2 && l.color in 1..3 && l.seconds in 1..299) {
                cruiseClocks[l.dir].update(l.color, l.seconds, now)
                seen[l.dir] = true
            }
        }
        for (d in 0..2) if (!seen[d]) cruiseClocks[d].clear()
        hasCruiseSnapshot = seen.any { it }
        val primary = lights.firstOrNull { it.color in 1..3 && it.seconds > 0 }
        if (primary != null) {
            singleClock.update(primary.color, primary.seconds, now)
        }
        lastDebug = "ACC_MULTI count=${lights.size}"
    }

    /**
     * v20：自动后台静默唤醒高德车机版并联动（无需手动开 2 个 App！）：
     * - 巡航全向多灯模式（默认）：唤醒车机版后台并静音，发 10010 保持在电子狗巡航态，持续输出全向 lightsData！
     * - 同步终点模式：唤醒车机版后台并静音，发 10038 同步终点导航。
     * - 若检测到车机版进程尚未冷启动（1.1s 内无任何广播），自动无动画唤醒一次并通过 10031 退后台指令 +
     *   REORDER_TO_FRONT 在 0.85s 内自动切回 MotoNav 界面。
     */
    fun syncStartNav(
        context: Context,
        destLat: Double,
        destLng: Double,
        destName: String = "目的地",
        returnToNav: Boolean = true
    ) {
        val appCtx = context.applicationContext
        if (linkMode == LINK_OFF) {
            Wifi3DDebug.amapAutoSyncLog = "车机联动已关闭"
            return
        }
        val pkg = resolveAmapAutoPackage(appCtx)
        if (pkg == null && lastBroadcastAt == 0L) {
            Wifi3DDebug.amapAutoSyncLog = "未安装高德车机版 (amapauto/amapautp)"
            return
        }
        val mode = linkMode
        val gen = ++syncGen
        sendAmapCommandsForMode(appCtx, mode, destLat, destLng, destName)

        // 检查高德车机版是否已在后台存活；若冷启动未运行，自动唤醒并立即切回 MotoNav
        tryStartAutoBackgroundService(appCtx)
        mainHandler.postDelayed({
            if (gen != syncGen || linkMode == LINK_OFF) return@postDelayed   // v47：已退出导航不拉起
            val alive = (SystemClock.elapsedRealtime() - lastBroadcastAt) < 15_000L
            if (!alive && SystemClock.elapsedRealtime() - lastColdWakeAt > 25_000L) {
                coldWakeAndReturnToMotoNav(appCtx, mode, destLat, destLng, destName, returnToNav, gen)
            }
        }, 1100L)
    }

    /** 手动/设置页一键后台唤醒车机版测试。 */
    fun wakeInBackgroundNow(context: Context, returnToMain: Boolean = true): Boolean {
        val appCtx = context.applicationContext
        if (!isAmapAutoInstalled(appCtx)) return false
        tryStartAutoBackgroundService(appCtx)
        sendMuteAndCruiseCommands(appCtx)
        coldWakeAndReturnToMotoNav(appCtx, LINK_CRUISE_MULTI, 0.0, 0.0, "", returnToNav = !returnToMain, gen = syncGen)
        return true
    }

    private fun tryStartAutoBackgroundService(appCtx: Context) {
        val pkg = resolveAmapAutoPackage(appCtx) ?: return
        val services = listOf(
            "com.autonavi.amapauto.background.AutoBackgroundService",
            "com.autonavi.amapauto.service.AutoService"
        )
        for (cls in services) {
            try {
                val si = Intent().setClassName(pkg, cls)
                appCtx.startService(si)
            } catch (_: Throwable) {}
        }
    }

    private fun sendBroadcastToAmap(appCtx: Context, block: Intent.() -> Unit) {
        val pkg = resolveAmapAutoPackage(appCtx)
        val intent = Intent(ACTION_RECV).apply {
            if (pkg != null) setPackage(pkg)
            addFlags(Intent.FLAG_INCLUDE_STOPPED_PACKAGES)
            putExtra("SOURCE_APP", "MotoNav")
            block()
        }
        appCtx.sendBroadcast(intent)
    }

    private fun sendMuteAndCruiseCommands(appCtx: Context) {
        // 静音导航与巡航播报，避免与 MotoNav 语音重叠
        sendBroadcastToAmap(appCtx) {
            putExtra("KEY_TYPE", 10047)
            putExtra("EXTRA_MUTE", 1)
            putExtra("EXTRA_CASUAL_MUTE", 1)
        }
        // 结束车机版残留路线，确保进入「巡航电子狗模式」以触发全方向 lightsData 广播
        sendBroadcastToAmap(appCtx) {
            putExtra("KEY_TYPE", 10010)
        }
        // 开启巡航电子狗播报状态（兼容支持 10064 的车机版）
        sendBroadcastToAmap(appCtx) {
            putExtra("KEY_TYPE", 10064)
            putExtra("EXTRA_OPEN", 1)
        }
    }

    private fun sendAmapCommandsForMode(
        appCtx: Context,
        mode: Int,
        destLat: Double,
        destLng: Double,
        destName: String
    ) {
        try {
            if (mode == LINK_CRUISE_MULTI || destLat == 0.0) {
                sendMuteAndCruiseCommands(appCtx)
                lastDebug = "CRUISE_MULTI sent to amapauto"
                Wifi3DDebug.amapAutoSyncLog = "已唤醒巡航全向多灯模式（静音+巡航态）"
                Wifi3DDebug.logEvent("AMAP", Wifi3DDebug.amapAutoSyncLog)
            } else if (mode == LINK_SYNC_NAVI) {
                sendBroadcastToAmap(appCtx) {
                    putExtra("KEY_TYPE", 10047)
                    putExtra("EXTRA_MUTE", 1)
                    putExtra("EXTRA_CASUAL_MUTE", 1)
                }
                sendBroadcastToAmap(appCtx) {
                    putExtra("KEY_TYPE", 10038)
                    putExtra("POINAME", destName)
                    putExtra("LAT", destLat)
                    putExtra("LON", destLng)
                    putExtra("DEV", 0)
                    putExtra("STYLE", 0)
                }
                lastDebug = "SYNC_NAVI sent to amapauto"
                Wifi3DDebug.amapAutoSyncLog = "已发静音+同步终点 (${"%.4f".format(destLat)},${"%.4f".format(destLng)})"
                Wifi3DDebug.logEvent("AMAP", Wifi3DDebug.amapAutoSyncLog)
            }
        } catch (e: Exception) {
            Wifi3DDebug.amapAutoSyncLog = "发送失败: ${e.message}"
        }
    }

    private fun coldWakeAndReturnToMotoNav(
        appCtx: Context,
        mode: Int,
        destLat: Double,
        destLng: Double,
        destName: String,
        returnToNav: Boolean,
        gen: Int
    ) {
        if (gen != syncGen) return
        try {
            val pkg = resolveAmapAutoPackage(appCtx) ?: return
            val launch = appCtx.packageManager.getLaunchIntentForPackage(pkg) ?: return
            lastColdWakeAt = SystemClock.elapsedRealtime()
            launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION)
            appCtx.startActivity(launch)
            Wifi3DDebug.amapAutoSyncLog = "检测到车机版未在后台运行，正在自动静默拉起并切回 MotoNav…"
            Wifi3DDebug.logEvent("AMAP", Wifi3DDebug.amapAutoSyncLog)

            mainHandler.postDelayed({
                if (gen != syncGen) return@postDelayed   // v47：退出后不把界面拉回来
                try {
                    sendAmapCommandsForMode(appCtx, mode, destLat, destLng, destName)
                    // 10031 = 高德车机版官方标准协议「高德退入后台运行」
                    sendBroadcastToAmap(appCtx) {
                        putExtra("KEY_TYPE", 10031)
                    }
                    val targetCls = if (returnToNav) NavActivity::class.java else MainActivity::class.java
                    val backIntent = Intent(appCtx, targetCls).apply {
                        addFlags(
                            Intent.FLAG_ACTIVITY_NEW_TASK or
                                Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or
                                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                                Intent.FLAG_ACTIVITY_NO_ANIMATION
                        )
                    }
                    appCtx.startActivity(backIntent)
                } catch (_: Throwable) {}
            }, 900L)
        } catch (e: Throwable) {
            Wifi3DDebug.logEvent("AMAP_ERR", "自动拉起异常: ${e.message}")
        }
    }

    /** Ask AMap Auto to stop navigation when MotoNav exits navigation. */
    fun syncStopNav(context: Context) {
        syncGen++   // v47：取消未执行的冷唤醒/拉回任务
        val appCtx = context.applicationContext
        if (isAmapAutoInstalled(appCtx) && linkMode != LINK_OFF) {
            try {
                sendBroadcastToAmap(appCtx) {
                    putExtra("KEY_TYPE", 10010)
                }
            } catch (_: Exception) {}
        }
        clearAllLights()
    }

    fun resolveAmapAutoPackage(context: Context): String? {
        detectedPkg?.let { cached ->
            try {
                context.packageManager.getPackageInfo(cached, 0)
                return cached
            } catch (_: Exception) {
                detectedPkg = null
            }
        }
        for (pkg in KNOWN_AMAP_PKGS) {
            try {
                context.packageManager.getPackageInfo(pkg, 0)
                detectedPkg = pkg
                return pkg
            } catch (_: Exception) {}
        }
        try {
            val list = context.packageManager.queryBroadcastReceivers(Intent(ACTION_RECV), 0)
            val found = list.firstOrNull()?.activityInfo?.packageName
            if (!found.isNullOrBlank()) {
                detectedPkg = found
                return found
            }
        } catch (_: Exception) {}
        return null
    }

    fun isAmapAutoInstalled(context: Context): Boolean =
        resolveAmapAutoPackage(context) != null || lastBroadcastAt > 0L

    private fun firstPositiveInt(b: Bundle, vararg keys: String): Int {
        for (k in keys) {
            if (!b.containsKey(k)) continue
            @Suppress("DEPRECATION")
            val v = when (val o = b.get(k)) {
                is Number -> o.toInt()
                is String -> o.toIntOrNull() ?: -1
                else -> -1
            }
            if (v in 1..299) return v
        }
        return -1
    }

    private fun firstSignedInt(b: Bundle, vararg keys: String): Int {
        for (k in keys) {
            if (!b.containsKey(k)) continue
            @Suppress("DEPRECATION")
            val v = when (val o = b.get(k)) {
                is Number -> o.toInt()
                is String -> o.toIntOrNull() ?: -999
                else -> -999
            }
            if (v != -999) return v
        }
        return -999
    }

    fun register(context: Context) {
        val appCtx = context.applicationContext
        appCtxRef = appCtx
        val prefs = appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        if (!prefs.getBoolean(KEY_LINK_MODE_V29_MIGRATED, false)) {
            val prev = prefs.getInt(KEY_LINK_MODE, LINK_SYNC_NAVI)
            val next = if (prev == LINK_CRUISE_MULTI) LINK_SYNC_NAVI else prev
            prefs.edit().putInt(KEY_LINK_MODE, next).putBoolean(KEY_LINK_MODE_V29_MIGRATED, true).apply()
        }
        linkMode = prefs.getInt(KEY_LINK_MODE, LINK_SYNC_NAVI).coerceIn(0, 2)
        colorScheme = prefs.getInt(KEY_COLOR_SCHEME, SCHEME_AUTO).coerceIn(0, 2)
        detectedJsonScheme = prefs.getInt(KEY_DETECTED_SCHEME, 0).coerceIn(0, 2)
        IphoneLightRelay.load(appCtx)
        if (registered) return
        registered = true
        val filter = IntentFilter(ACTION_SEND).apply {
            addAction(ACTION_HOUGE_LIGHT)
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                appCtx.registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED)
            } else {
                @Suppress("DEPRECATION")
                appCtx.registerReceiver(receiver, filter)
            }
        } catch (_: Exception) {
            registered = false
        }
    }

    fun unregister(context: Context) {
        if (!registered) return
        registered = false
        try { context.applicationContext.unregisterReceiver(receiver) } catch (_: Exception) {}
        clearAllLights()
    }

    private fun isStationaryNow(): Boolean = NaviBridge.uiSpeed in -1..3

    @Synchronized
    fun current(): LightCountdown? {
        if (linkMode == LINK_OFF) return null
        if (previewActive(2)) {
            val t = (SystemClock.elapsedRealtime() / 1000L).toInt()
            val phase = (t / 8) % 3
            val col = when (phase) { 0 -> 1; 1 -> 2; else -> 3 }
            val sec = 8 - (t % 8)
            return LightCountdown(col, sec, SystemClock.elapsedRealtime())
        }
        val now = SystemClock.elapsedRealtime()
        val rem = singleClock.remainingSec(now, isStationaryNow())
        return if (rem > 0 && singleClock.color in 1..3) {
            LightCountdown(singleClock.color, rem, singleClock.seenAtMs)
        } else null
    }

    /**
     * Returns live directional lights ([LEFT, STRAIGHT, RIGHT]) when cruise/multi-light data
     * or >=2 directional clocks are active. Missing directions are shown as neutral grey dots.
     */
    @Synchronized
    fun currentMultiLights(): List<DirLight> {
        if (linkMode == LINK_OFF) return emptyList()
        if (previewActive(1)) {
            val t = (SystemClock.elapsedRealtime() / 1000L).toInt()
            val leftSec = 24 - (t % 24)
            val straightSec = 14 - (t % 14)
            return listOf(
                DirLight(DIR_LEFT, 1, leftSec),
                DirLight(DIR_STRAIGHT, 2, straightSec),
                DirLight(DIR_RIGHT, 0, 0)
            )
        }
        val now = SystemClock.elapsedRealtime()
        val stationary = isStationaryNow()

        // 1. 优先输出巡航广播版 `lightsData` 全向灯组快照（即使该路口只有 1 个方向有灯，也按左/直/右三向灯组清晰显示）
        if (hasCruiseSnapshot) {
            val list = listOf(DIR_LEFT, DIR_STRAIGHT, DIR_RIGHT).map { slot ->
                val c = cruiseClocks[slot]
                val rem = c.remainingSec(now, stationary)
                if (rem > 0 && c.color in 1..3) DirLight(slot, c.color, rem) else DirLight(slot, 0, 0)
            }
            if (list.any { it.color in 1..3 && it.seconds > 0 }) return list
            hasCruiseSnapshot = false
        }

        // 2. 若标准单向广播同时积累了 >=2 个有效方向，也渲染三向灯卡
        val navList = listOf(DIR_LEFT, DIR_STRAIGHT, DIR_RIGHT).map { slot ->
            val c = navDirClocks[slot]
            val rem = c.remainingSec(now, stationary)
            if (rem > 0 && c.color in 1..3) DirLight(slot, c.color, rem) else DirLight(slot, 0, 0)
        }
        return if (navList.count { it.color in 1..3 && it.seconds > 0 } >= 2) navList else emptyList()
    }
}
