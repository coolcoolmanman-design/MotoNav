package com.example.motonav

import android.annotation.SuppressLint
import android.content.Context
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.util.Calendar
import java.util.concurrent.Executors
import kotlin.math.roundToInt

/**
 * v38：100% 纯 Google 海外导航引擎（零高德 SDK 依赖）。
 * - 定位：Android 原生 LocationManager（GPS + Network 融合，直接输出全球通用 WGS-84，无需高德/Play Services）
 * - 偏航重算：Google Routes API v2（[GoogleOverseas.loadRoutes]，未填 Key 时自动走 OSRM 全球路网兜底）
 * - 圆屏同步：复用现有 BLE 导航协议与 MapFeeder（海外激活期间 MapFeeder 自动切至 Google Static Maps 栅格底图）
 */
object GoogleOverseasGuide {
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var appContext: Context? = null
    private var locMgr: LocationManager? = null
    private var locListener: LocationListener? = null
    private var tracker: MotorTrack? = null
    private var generation = 0
    private var requestInFlight = false
    private var lastRetryAt = -30_000L

    @Volatile var active = false; private set
    @Volatile var arrived = false; private set
    @Volatile var simulation = false; private set
    @Volatile var paused = false; private set
    @Volatile var twoWheeler = false; private set
    @Volatile var sourceLabel = "Google"; private set
    @Volatile var route: WebMotorRoute? = null; private set
    @Volatile var lat = Double.NaN; private set
    @Volatile var lng = Double.NaN; private set
    @Volatile var bearing = 0f; private set
    @Volatile var speed = 0; private set
    @Volatile var turnMeters = 0; private set
    @Volatile var remaining = 0; private set
    @Volatile var remainingS = 0; private set
    @Volatile var direction = "S"; private set
    @Volatile var instruction = "等待定位"; private set
    @Volatile var status = "未开始"; private set
    @Volatile var rerouting = false; private set
    @Volatile var simulationKmh = 45
    @Volatile var lastFixAt = 0L; private set
    @Volatile var tripM = 0.0; private set
    @Volatile var tripMax = 0; private set
    @Volatile var startedAt = 0L; private set

    private var routeSent = ""
    private var lastLat = Double.NaN
    private var lastLng = Double.NaN
    private var simProgress = 0.0
    private var lastSimAt = 0L
    private var lastVoice = ""
    private var lastVoiceAt = 0L
    private var roadSent = ""
    private var footerSent = ""
    private var hasFix = false
    private var progress = 0.0
    private var lastFixElapsed = 0L

    @SuppressLint("MissingPermission")
    fun start(context: Context, chosen: WebMotorRoute, emulate: Boolean, isTwoWheeler: Boolean = false, srcLabel: String = "Google") {
        stop(false)
        WebMotorGuide.stop(false)
        NaviBridge.prepareWebMotorNavigation()
        appContext = context.applicationContext
        generation++
        route = chosen
        tracker = chosen.tracker()
        active = true
        arrived = false
        simulation = emulate
        twoWheeler = isTwoWheeler
        sourceLabel = srcLabel
        paused = false
        simProgress = 0.0
        lastSimAt = 0L
        lat = Double.NaN
        lng = Double.NaN
        hasFix = false
        progress = 0.0
        speed = 0
        tripM = 0.0
        tripMax = 0
        lastLat = Double.NaN
        lastLng = Double.NaN
        startedAt = SystemClock.elapsedRealtime()
        lastFixAt = startedAt
        lastFixElapsed = 0L
        remaining = chosen.distance
        remainingS = chosen.seconds
        instruction = "等待定位"
        status = if (emulate) "$srcLabel 模拟导航" else "正在获取手机原生 GPS（WGS-84）…"
        routeSent = ""
        roadSent = ""
        footerSent = ""
        lastVoice = ""
        lastRetryAt = -30_000L
        requestInFlight = false
        rerouting = false

        MapFeeder.applyPendingTransportMode()   // v47：传输模式会话边界生效
        // v43：严格遵循用户的 Wi-Fi 3D / BLE 选择（Wi-Fi 3D 模式下使用 GoogleWifi3DStreamHost 原生 3D 推流！）
        val useWifi3d = MapFeeder.useWifi3d() && GoogleCaptureHost.hasManifestKey(context.applicationContext)
        if (useWifi3d) {
            BleLink.enterWifi3dMode(1400L)
            GoogleWifi3DStreamHost.start(context.applicationContext, chosen)
        } else {
            BleLink.resumeIfPaused(context.applicationContext)
            MapFeeder.onNaviStart()
            MapFeeder.setGhost(null)
            BleLink.send("#z,0"); BleLink.send("#j"); BleLink.send("#k"); BleLink.send("#g"); BleLink.send("#c")
            BleLink.send("#y,0"); BleLink.send("#x,0")
        }
        RideRecorder.start("海外Google", chosen.request.end.name, emulate)
        NaviVoice.load(context)
        NaviVoice.muted = context.getSharedPreferences("motonav", 0).getBoolean("nav_muted", false)

        if (!emulate) {
            val epoch = generation
            val lm = context.applicationContext.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
            locMgr = lm
            if (lm == null) {
                status = "无法获取系统定位服务"
            } else {
                val listener = object : LocationListener {
                    override fun onLocationChanged(loc: Location) {
                        main.post {
                            if (!active || generation != epoch) return@post
                            if (loc.elapsedRealtimeNanos <= lastFixElapsed && lastFixElapsed > 0L) return@post
                            lastFixElapsed = loc.elapsedRealtimeNanos
                            val hdg = if (loc.hasBearing() && loc.bearing >= 0f) loc.bearing else bearing
                            val mps = if (loc.hasSpeed() && loc.speed >= 0f) loc.speed.toDouble() else 0.0
                            offer(loc.latitude, loc.longitude, loc.accuracy.toDouble(), mps, hdg, loc.time)
                        }
                    }
                    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
                    override fun onProviderEnabled(provider: String) {}
                    override fun onProviderDisabled(provider: String) {}
                }
                locListener = listener
                runCatching {
                    if (lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                        lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 800L, 0f, listener, Looper.getMainLooper())
                    }
                }
                runCatching {
                    if (lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)) {
                        lm.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, 2000L, 5f, listener, Looper.getMainLooper())
                    }
                }
                runCatching {
                    val last = lm.getLastKnownLocation(LocationManager.GPS_PROVIDER)
                        ?: lm.getLastKnownLocation(LocationManager.NETWORK_PROVIDER)
                    // v47：last-known 必须新鲜（≤15s）且精度合格才参与导航判定，
                    // 旧定位在起终点附近会造成假进度/假偏航/假到达
                    if (last != null) {
                        val ageMs = System.currentTimeMillis() - last.time
                        val accOk = last.hasAccuracy() && last.accuracy in 0f..50f
                        if (ageMs in 0..15_000L && accOk) {
                            val mps = if (last.hasSpeed() && last.speed >= 0f) last.speed.toDouble() else 0.0
                            offer(last.latitude, last.longitude, last.accuracy.toDouble(), mps, last.bearing, last.time)
                        } else {
                            status = "等待新鲜 GPS 定位（旧定位已忽略）…"
                        }
                    }
                }
            }
        }
        main.post(tick)
    }

    private val tick = object : Runnable {
        override fun run() {
            if (!active) return
            val t = SystemClock.elapsedRealtime()
            if (simulation && !paused) {
                val track = tracker ?: return
                val dt = if (lastSimAt == 0L) 0.0 else ((t - lastSimAt) / 1000.0).coerceIn(0.0, 2.0)
                simProgress = (simProgress + simulationKmh / 3.6 * dt).coerceAtMost(track.total)
                val p = track.at(simProgress)
                val q = track.at((simProgress + 5).coerceAtMost(track.total))
                val heading = if (simProgress < track.total) MotorTrack.bearing(p[0], p[1], q[0], q[1]) else bearing
                offer(p[0], p[1], 3.0, if (simProgress < track.total) simulationKmh / 3.6 else 0.0, heading, System.currentTimeMillis())
                lastSimAt = t
            }
            if (!simulation && t - lastFixAt > 12000) {
                status = "GPS 信号弱，等待手机原生 WGS-84 定位…"
                BleLink.send("#x,1")
            }
            main.postDelayed(this, if (simulation) 200L else 1000L)
        }
    }

    fun togglePause() { paused = !paused; lastSimAt = 0L }

    fun cycleSimSpeed() {
        simulationKmh = when (simulationKmh) {
            45 -> 90
            90 -> 150
            else -> 45
        }
    }

    private fun offer(la: Double, lo: Double, accuracy: Double, mps: Double, heading: Float, wall: Long) {
        if (!active) return
        val track = tracker ?: return
        val result = track.update(la, lo, accuracy, mps, SystemClock.elapsedRealtime())
        if (result == null) {
            status = "定位精度不足或位置跳变（acc=${accuracy.roundToInt()}m）"
            return
        }
        lat = la; lng = lo; bearing = heading; lastFixAt = SystemClock.elapsedRealtime(); hasFix = true
        speed = (mps * 3.6).roundToInt().coerceIn(0, 250)
        tripMax = maxOf(tripMax, speed)
        if (!lastLat.isNaN()) {
            val d = MotorTrack.distance(lastLat, lastLng, la, lo)
            if (d < 300) tripM += d
        }
        lastLat = la; lastLng = lo; progress = result.progress
        if (!simulation) RideRecorder.onFix(la, lo, wall, System.currentTimeMillis(), accuracy, speed.toDouble())
        Brightness.updateLocation(la, lo)
        MapFeeder.onLocation(la, lo, heading, speed)

        val r = route ?: return
        if (routeSent != r.key && MapFeeder.onRoute(r.key, r.points)) routeSent = r.key
        val stepIndex = r.steps.indexOfFirst { track.cum[it.endIndex] > result.progress + 2 }.let { if (it < 0) r.steps.lastIndex else it }
        val step = r.steps[stepIndex]
        val stepLength = track.cum[step.endIndex] - track.cum[step.startIndex]
        val fraction = if (stepLength > 0) ((track.cum[step.endIndex] - result.progress) / stepLength).coerceIn(0.0, 1.0) else 0.0
        turnMeters = (step.distance * fraction).roundToInt()
        remaining = turnMeters + r.steps.drop(stepIndex + 1).sumOf { it.distance }
        remainingS = (step.duration * fraction).roundToInt() + r.steps.drop(stepIndex + 1).sumOf { it.duration }
        direction = step.dir
        instruction = step.instruction.ifBlank { step.action }.ifBlank { "沿当前道路行驶" }

        status = when {
            requestInFlight -> "偏航，正在用 Google 重算路线…"
            result.offRoute -> "已偏离路线 · 距路线 ${result.offset.roundToInt()} 米"
            simulation -> "$sourceLabel 模拟 · ${simulationKmh} km/h"
            else -> "$sourceLabel 实路 · WGS-84 精度 ${accuracy.roundToInt()} 米"
        }

        if (GoogleWifi3DStreamHost.isRunning) {
            val totalM = r.distance.coerceAtLeast(1)
            val tripProg = (1f - remaining.toFloat() / totalM.toFloat()).coerceIn(0f, 1f)
            GoogleWifi3DStreamHost.updateFrame(
                lat = la,
                lng = lo,
                bearingDeg = heading,
                speedKmh = speed,
                hud = RoundHudOverlayView.HudState(
                    dir = direction,
                    distM = turnMeters,
                    speedKmh = speed,
                    roadName = instruction,
                    remainM = remaining,
                    remainS = remainingS,
                    bearingDeg = heading,
                    tripProgress = tripProg,
                    isNight = MapFeeder.nightNow,
                    routeTotalM = r.distance,
                    rerouting = rerouting
                )
            )
        }
        BleLink.send("#x,0"); BleLink.send("#v,$speed")
        if (!result.offRoute) {
            BleLink.send("$direction,$turnMeters")
            val text = instruction.take(160)
            if (text != roadSent) { roadSent = text; sendText(0, text, 290, 26f, 18f) }
            val calendar = Calendar.getInstance().apply { add(Calendar.SECOND, remainingS) }
            val hhmm = calendar.get(Calendar.HOUR_OF_DAY) * 100 + calendar.get(Calendar.MINUTE)
            BleLink.send("#e,$remaining,$hhmm,0")
            val foot = "${"%.1f".format(remaining / 1000.0)}km · ${"%02d:%02d".format(hhmm / 100, hhmm % 100)}到达"
            if (foot != footerSent) { footerSent = foot; sendText(1, foot, 240, 19f, 15f) }
            // v44：智能降噪语音播报（跳过普通直行、仅 300m / 50m 两档、全局 8 秒冷却）
            val isStraightOnly = step.dir == "S" && step.action == "直行"
            val bucket = when {
                turnMeters <= 60 -> 0
                turnMeters in 200..360 -> 1
                else -> -1
            }
            val nowEl = SystemClock.elapsedRealtime()
            if (!isStraightOnly && bucket >= 0) {
                val voiceKey = "${r.key}:$stepIndex:$bucket"
                val cooldownOk = (bucket == 0 && turnMeters <= 45) || (nowEl - lastVoiceAt >= 8000L)
                if (voiceKey != lastVoice && cooldownOk) {
                    lastVoice = voiceKey
                    lastVoiceAt = nowEl
                    if (!NaviVoice.muted) NaviVoice.speak("前方${turnMeters}米，$instruction")
                }
            }
        }
        if (result.arrived) complete()
        else if (!simulation && result.offRoute) reroute()
        else if (!result.offRoute && !requestInFlight && rerouting) { rerouting = false; BleLink.send("#y,0") }
    }

    private fun sendText(slot: Int, text: String, width: Int, size: Float, min: Float) {
        val img = TextImage.render(text, width, size, min)
        if (img != null) BleLink.sendImage(slot, img.w, img.h, img.data)
    }

    fun reroute() {
        val ctx = appContext ?: return
        if (!active || simulation || !hasFix || requestInFlight) return
        val t = SystemClock.elapsedRealtime()
        if (t - lastRetryAt < 25000) return
        lastRetryAt = t; requestInFlight = true; rerouting = true
        val epoch = generation
        val old = route ?: return
        val req = old.request.copy(start = MotorPoint(lat, lng, "当前位置"))
        status = "正在用 Google 重算路线…"; BleLink.send("#y,1")
        if (!NaviVoice.muted) NaviVoice.speak("已偏离路线，正在重新规划")
        worker.execute {
            val result = runCatching { GoogleOverseas.loadRoutes(ctx, req, twoWheeler = twoWheeler) }
            main.post {
                if (!active || epoch != generation) return@post
                requestInFlight = false
                result.onSuccess { res ->
                    val next = res.routes.first()
                    route = next; tracker = next.tracker(); sourceLabel = res.sourceLabel
                    routeSent = ""; lastVoice = ""; progress = 0.0
                    rerouting = false; BleLink.send("#y,0")
                    if (GoogleWifi3DStreamHost.isRunning) GoogleWifi3DStreamHost.updateRoute(next)
                    remaining = next.distance; remainingS = next.seconds
                    status = "Google 路线已重算，等待新定位"
                }.onFailure {
                    status = "重算失败：${it.message}；25 秒后重试"
                }
            }
        }
    }

    private fun complete() {
        if (!active || arrived) return
        arrived = true; active = false; remaining = 0; turnMeters = 0; status = "已到达目的地"
        instruction = "已到达目的地"; direction = "A"
        stopLocationUpdates()
        main.removeCallbacks(tick); RideRecorder.stop()
        BleLink.send("#y,0"); BleLink.send("#x,0")
        val minutes = ((SystemClock.elapsedRealtime() - startedAt) / 60000).toInt()
        if (GoogleWifi3DStreamHost.isRunning) {
            GoogleWifi3DStreamHost.showArrival(Wifi3DStreamHost.ArrivalSummary(tripM.roundToInt(), minutes.coerceAtLeast(1), tripMax), 3500L)
        }
        BleLink.sendEvent("#O${tripM.roundToInt()}/$minutes/$tripMax")
        BleLink.send("A,0")
        if (!NaviVoice.muted) NaviVoice.speak("已到达目的地")
    }

    private fun stopLocationUpdates() {
        val listener = locListener
        if (listener != null) {
            runCatching { locMgr?.removeUpdates(listener) }
        }
        locListener = null
        locMgr = null
    }

    fun stop(sendCancel: Boolean = true) {
        val hadSession = route != null
        generation++; active = false; requestInFlight = false; hasFix = false; arrived = false
        main.removeCallbacks(tick)
        NaviVoice.stopSpeech()
        stopLocationUpdates()
        if (hadSession) RideRecorder.stop()
        if (GoogleWifi3DStreamHost.isRunning) GoogleWifi3DStreamHost.stop()
        GoogleCaptureHost.releaseM04Host()
        route = null; tracker = null; status = "海外导航已退出"
        if (hadSession && sendCancel) { BleLink.send("#y,0"); BleLink.send("#x,0"); BleLink.send("C") }
    }
}
