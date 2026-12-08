package com.example.motonav

import android.content.Context
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Centralized diagnostic collector for Wi-Fi 3D streaming, junction enlargements (showCross / showModeCross),
 * auto-shutdown/disconnect events, and AMap Auto traffic-light broadcast/accessibility reception.
 * Rendered directly inside the「地图 Key」page with one-tap copy.
 */
object Wifi3DDebug {
    private val fmt = SimpleDateFormat("HH:mm:ss", Locale.CHINA)
    private fun ts() = fmt.format(Date())

    // 1. Junction enlargement stats
    @Volatile var showCrossCount = 0
    @Volatile var showModeCrossCount = 0
    @Volatile var hideCrossCount = 0
    @Volatile var mirrorHitCount = 0
    @Volatile var lastShowCross = "未触发"
    @Volatile var lastShowModeCross = "未触发"
    @Volatile var lastModeCrossDetail = "未调用"
    @Volatile var lastNaviViewSnapshot = "未扫描"

    // 2. Wi-Fi 3D stream & disconnect/shutdown diagnostics
    @Volatile var wifiConnectCount = 0
    @Volatile var wifiDisconnectCount = 0
    @Volatile var lastWifiEvent = "未启动"
    @Volatile var totalFramesSent = 0L
    @Volatile var lastTrafficSummary = "尚未拉取实时路况"

    // 3. AMap Auto traffic-light broadcast diagnostics
    @Volatile var amapAutoSyncLog = "未触发"
    @Volatile var amapBroadcastTotal = 0
    private val recentBroadcasts = ArrayDeque<String>()
    private val keyTypeSamples = LinkedHashMap<Int, String>()
    private val recentEvents = ArrayDeque<String>()

    @Synchronized fun logEvent(tag: String, msg: String) {
        recentEvents.addFirst("${ts()} [$tag] $msg")
        while (recentEvents.size > 25) recentEvents.removeLast()
    }

    @Synchronized fun recordBroadcast(keyType: Int, summary: String) {
        amapBroadcastTotal++
        keyTypeSamples[keyType] = "${ts()} $summary"
        recentBroadcasts.addFirst("${ts()} KEY_TYPE=$keyType | $summary")
        while (recentBroadcasts.size > 6) recentBroadcasts.removeLast()
    }

    @Synchronized fun clear() {
        showCrossCount = 0
        showModeCrossCount = 0
        hideCrossCount = 0
        mirrorHitCount = 0
        lastShowCross = "已清空"
        lastShowModeCross = "已清空"
        lastModeCrossDetail = "已清空"
        lastNaviViewSnapshot = "已清空"
        wifiConnectCount = 0
        wifiDisconnectCount = 0
        totalFramesSent = 0L
        amapBroadcastTotal = 0
        recentBroadcasts.clear()
        keyTypeSamples.clear()
        recentEvents.clear()
    }

    @Synchronized fun buildReport(ctx: Context): String {
        val detectedPkg = AmapAutoTrafficReceiver.resolveAmapAutoPackage(ctx)
        val amapAutoInfo = if (detectedPkg != null) {
            try {
                val pi = ctx.packageManager.getPackageInfo(detectedPkg, 0)
                "已安装 ($detectedPkg v${pi.versionName})"
            } catch (_: Exception) {
                "已安装 ($detectedPkg)"
            }
        } else if (amapBroadcastTotal > 0) {
            "已检测到广播（共存版）"
        } else {
            "未安装"
        }
        val accOn = AmapProbe.screenEnabled(ctx)
        val curLight = AmapAutoTrafficReceiver.current()
        val curMulti = AmapAutoTrafficReceiver.currentMultiLights()

        val sb = StringBuilder()
        sb.append("=== MotoNav 3D v31 调试信息 (${ts()}) ===\n")
        sb.append("[Wi-Fi 推流 / 断连]\n")
        sb.append("  BLE：${BleLink.status}\n")
        sb.append("  Wi-Fi：${WifiStreamLink.status} | 已连=${WifiStreamLink.connected} | ${WifiStreamLink.sentFps}fps ${WifiStreamLink.sentKbps}KB/s\n")
        sb.append("  统计：连接=${wifiConnectCount}次 断开=${wifiDisconnectCount}次 累计帧=${totalFramesSent}\n")
        sb.append("  实时路况：${lastTrafficSummary}\n")
        sb.append("  最近：${lastWifiEvent}\n\n")

        sb.append("[路口放大图诊断]\n")
        sb.append("  showCross(实景)=${showCrossCount}次 | showModeCross(普通矢量)=${showModeCrossCount}次 | hide=${hideCrossCount}次 | 镜像=${mirrorHitCount}次\n")
        sb.append("  最近 showCross：${lastShowCross}\n")
        sb.append("  最近 showModeCross：${lastShowModeCross}\n")
        sb.append("  矢量渲染详情：${lastModeCrossDetail}\n")
        sb.append("  AMapNaviView可见控件：${lastNaviViewSnapshot}\n\n")

        sb.append("[高德车机版信号灯读秒]\n")
        sb.append("  高德车机版：${amapAutoInfo} | 模式：${AmapAutoTrafficReceiver.LINK_MODE_NAMES[AmapAutoTrafficReceiver.linkMode]}\n")
        sb.append("  同步/唤醒状态：${amapAutoSyncLog}\n")
        sb.append("  无障碍读取：${if (accOn) "已开启" else "未开启"} (读到 ${AmapProbe.screenCount} 次)\n")
        val pvLabel = when (AmapAutoTrafficReceiver.previewMode) {
            1 -> "多灯预览中(请点灯效切回实况!)"
            2 -> "单灯预览中(请点灯效切回实况!)"
            else -> "实况"
        }
        sb.append("  当前倒计时(${pvLabel})：单灯=${curLight?.let { "色${it.color}/${it.seconds}s" } ?: "无"} | 多灯=${curMulti.size}路\n")
        sb.append("  最近有效60073读秒：${AmapAutoTrafficReceiver.last60073Valid}\n")
        sb.append("  收到车机广播总数：${amapBroadcastTotal} 条（${keyTypeSamples.size} 种 KEY_TYPE）\n")
        if (keyTypeSamples.isEmpty()) {
            sb.append("  广播类型汇总：（尚未收到任何 AUTONAVI_STANDARD_BROADCAST_SEND）\n")
        } else {
            sb.append("  所有见过的 KEY_TYPE：\n")
            keyTypeSamples.forEach { (kt, sample) ->
                sb.append("    • KEY_TYPE=$kt | $sample\n")
            }
        }
        sb.append("\n[最近关键事件]\n")
        if (recentEvents.isEmpty()) {
            sb.append("  （暂无）\n")
        } else {
            recentEvents.take(12).forEach { sb.append("  • ").append(it).append('\n') }
        }
        return sb.toString().trimEnd()
    }
}
