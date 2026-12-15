package com.example.motonav

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.NetworkInterface
import java.util.concurrent.Executors

/**
 * v35：将安卓端收到的高德车机版信号灯读秒（60073 多向/单灯、星月轨 hougeLight）
 * 实时通过局域网 UDP 19876 转发给 iPhone MotoNav（0.16.2.209+ ExternalLightReceiver）。
 *
 * - iPhone 开个人热点给安卓副机时，零配置自动直达 172.20.10.1:19876 + 子网广播；
 * - 同一 Wi-Fi 下也可在设置里手填 iPhone 局域网 IP 进行单播。
 */
object IphoneLightRelay {
    const val UDP_PORT = 19876
    private const val PREFS_NAME = "motonav"
    private const val KEY_ENABLED = "iphone_light_relay"
    private const val KEY_TARGET_IP = "iphone_light_target_ip"

    @Volatile var enabled: Boolean = false
        private set
    @Volatile var targetIp: String = ""
        private set
    @Volatile var sentCount: Long = 0L
        private set
    @Volatile var lastSummary: String = "尚未发送"
        private set

    private val executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "IphoneLightRelay").apply { isDaemon = true }
    }

    fun load(context: Context) {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        enabled = prefs.getBoolean(KEY_ENABLED, false)
        targetIp = prefs.getString(KEY_TARGET_IP, "")?.trim().orEmpty()
    }

    fun setEnabled(context: Context, on: Boolean) {
        enabled = on
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit().putBoolean(KEY_ENABLED, on).apply()
        if (!on) {
            lastSummary = "已关闭"
        } else {
            lastSummary = "已开启，等待读秒"
        }
    }

    fun setTargetIp(context: Context, ip: String) {
        val clean = ip.trim()
        targetIp = clean
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit().putString(KEY_TARGET_IP, clean).apply()
    }

    /** 转发多向读秒（slot: 0=左 1=直 2=右；color: 1=红 2=绿 3=黄） */
    fun sendMulti(lights: List<AmapAutoTrafficReceiver.DirLight>) {
        if (!enabled) return
        val valid = lights.filter { it.color in 1..3 && it.seconds in 1..999 }
        if (valid.isEmpty()) {
            sendClear()
            return
        }
        val arr = JSONArray()
        for (l in valid) {
            val o = JSONObject()
            o.put("status", l.color - 1)   // iOS 协议: 0=红, 1=绿, 2=黄
            o.put("countdown", l.seconds)
            o.put("dir", l.dir + 1)        // iOS 协议: 1=左, 2=直, 3=右
            arr.put(o)
        }
        val root = JSONObject().apply {
            put("lightsCount", arr.length())
            put("lightsData", arr)
        }
        val tag = valid.joinToString(" ") { "${dirTag(it.dir)}:${colorTag(it.color)}${it.seconds}s" }
        dispatchUdp(root.toString(), tag)
    }

    /** 转发单灯读秒（color: 1=红 2=绿 3=黄；slot: 0=左 1=直 2=右 -1=未知） */
    fun sendSingle(color: Int, sec: Int, slot: Int) {
        if (!enabled) return
        if (color !in 1..3 || sec !in 1..999) return
        val dirCode = if (slot in 0..2) slot + 1 else 2
        val root = JSONObject().apply {
            put("status", color - 1)
            put("countdown", sec)
            put("dir", dirCode)
        }
        dispatchUdp(root.toString(), "单灯 ${dirTag(slot)}:${colorTag(color)}${sec}s")
    }

    /** 转发过路口清空 */
    fun sendClear() {
        if (!enabled) return
        dispatchUdp("{\"clearLights\":true}", "clear")
    }

    /** 设置页手动发一包测试数据，方便桌面验证 Android → iPhone → 圆屏全链路 */
    fun sendTestPacket() {
        val payload = "{\"lightsData\":[{\"status\":0,\"countdown\":35,\"dir\":1},{\"status\":1,\"countdown\":22,\"dir\":2}]}"
        dispatchUdp(payload, "测试包 左:红35s 直:绿22s")
    }

    private fun dispatchUdp(json: String, tag: String) {
        val customIp = targetIp
        executor.execute {
            val bytes = json.toByteArray(Charsets.UTF_8)
            val targets = LinkedHashSet<InetAddress>()
            if (customIp.isNotEmpty()) {
                try {
                    targets.add(InetAddress.getByName(customIp))
                } catch (e: Exception) {
                    lastSummary = "目标IP无效($customIp)"
                    return@execute
                }
            } else {
                // 1) iPhone 个人热点默认网关（零配置直达）
                try { targets.add(InetAddress.getByName("172.20.10.1")) } catch (_: Exception) {}
                // 2) 当前 Wi-Fi 子网定向广播（兼容路由器屏蔽 255.255.255.255 的情况）
                try {
                    val ifaces = NetworkInterface.getNetworkInterfaces()
                    while (ifaces != null && ifaces.hasMoreElements()) {
                        val ni = ifaces.nextElement()
                        if (!ni.isUp || ni.isLoopback) continue
                        for (ia in ni.interfaceAddresses) {
                            val bc = ia.broadcast
                            if (bc is Inet4Address) targets.add(bc)
                        }
                    }
                } catch (_: Exception) {}
                // 3) 全局局域网广播兜底
                try { targets.add(InetAddress.getByName("255.255.255.255")) } catch (_: Exception) {}
            }

            var ok = 0
            var lastErr = ""
            try {
                DatagramSocket().use { sock ->
                    sock.broadcast = true
                    for (addr in targets) {
                        try {
                            sock.send(DatagramPacket(bytes, bytes.size, addr, UDP_PORT))
                            ok++
                        } catch (e: Exception) {
                            lastErr = e.message ?: "send fail"
                        }
                    }
                }
            } catch (e: Exception) {
                lastErr = e.message ?: "socket fail"
            }

            if (ok > 0) {
                sentCount++
                lastSummary = "$tag (${if (customIp.isNotEmpty()) customIp else "自动${ok}目标"})"
            } else if (lastErr.isNotEmpty()) {
                lastSummary = "发送失败: $lastErr"
            }
        }
    }

    fun diagSummary(): String {
        if (!enabled) return "未开启"
        val dest = if (targetIp.isNotEmpty()) targetIp else "自动(172.20.10.1+广播)"
        return "已开启 → $dest:$UDP_PORT | 已发${sentCount}包 | 最近: $lastSummary"
    }

    private fun dirTag(slot: Int): String = when (slot) {
        AmapAutoTrafficReceiver.DIR_LEFT -> "左"
        AmapAutoTrafficReceiver.DIR_RIGHT -> "右"
        else -> "直"
    }

    private fun colorTag(col: Int): String = when (col) {
        1 -> "红"
        2 -> "绿"
        3 -> "黄"
        else -> "?"
    }
}
