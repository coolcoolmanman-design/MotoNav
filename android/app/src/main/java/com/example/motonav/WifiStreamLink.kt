package com.example.motonav

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiInfo
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.io.BufferedOutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/**
 * Pure Wi-Fi TCP JPEG + Command streamer for MotoNavFull (ESP32-S3, 192.168.4.1:9001).
 * - Uses WifiNetworkSpecifier + network.bindSocket(socket) so 4G/5G stays online for AMap.
 * - Protocol:
 *     "MJ01" + u32 len + JPEG bytes (latest-frame-wins, zero lag buildup)
 *     "CMD\0" + u32 len + UTF-8 command (e.g. "#WIFI3D,0" to return to BLE mode)
 */
object WifiStreamLink {
    const val DEFAULT_SSID = "MotoNav-Stream"
    const val DEFAULT_PASS = "12345678"
    const val DEFAULT_HOST = "192.168.4.1"
    const val DEFAULT_PORT = 9001

    @Volatile var status: String = "未启动"
        private set
    @Volatile var connected: Boolean = false
        private set
    @Volatile var sentFps: Int = 0
        private set
    @Volatile var sentKbps: Int = 0
        private set
    // v31 圆屏能力握手：默认 466（原版固件）；SDGOODS 固件连上后发送 CAP,PANEL=360 自动切 360
    @Volatile var panelSide: Int = 466
        private set
    @Volatile var onPanelSide: ((Int) -> Unit)? = null

    private val running = AtomicBoolean(false)
    @Volatile private var exiting = false
    @Volatile private var exitLatch: CountDownLatch? = null
    private val latestJpeg = AtomicReference<ByteArray?>(null)
    private val cmdQueue = ConcurrentLinkedQueue<String>()
    private val pktQueue = ConcurrentLinkedQueue<Pair<ByteArray, ByteArray>>()
    private val signal = Object()

    private var cm: ConnectivityManager? = null
    private var netCallback: ConnectivityManager.NetworkCallback? = null
    @Volatile private var boundNetwork: Network? = null
    private var worker: Thread? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var retryCount = 0
    private var retryRunnable: Runnable? = null
    // v47 会话隔离：每次 start/stop 递增 generation，旧 worker/回调/reader 全程校验，
    // stop 时主动 close socket 解除阻塞读写，避免 stop/start 双 worker 抢队列
    private val generation = AtomicInteger(0)
    @Volatile private var activeSocket: Socket? = null
    @Volatile private var exitGen = -1
    private fun isCurrent(gen: Int) = running.get() && generation.get() == gen

    fun start(
        context: Context,
        ssid: String = DEFAULT_SSID,
        pass: String = DEFAULT_PASS,
        host: String = DEFAULT_HOST,
        port: Int = DEFAULT_PORT
    ) {
        if (!running.compareAndSet(false, true)) return
        val gen = generation.incrementAndGet()
        exiting = false
        exitLatch = null
        cmdQueue.clear()
        pktQueue.clear()
        latestJpeg.set(null)
        retryCount = 0
        panelSide = 466
        val appCtx = context.applicationContext
        status = "等待圆屏开启热点 $ssid…"
        Wifi3DDebug.lastWifiEvent = "启动Wi-Fi推流(1.2s后请求热点 $ssid)"
        Wifi3DDebug.logEvent("WIFI", Wifi3DDebug.lastWifiEvent)

        // 先检查手机是否已经手动连上圆屏热点；否则延迟 1.2s 等圆屏收到 #WIFI3D,1 并拉起 SoftAP 后再发起请求，避免首轮扫描扑空
        if (!tryBindExistingHotspot(appCtx, ssid, pass, gen)) {
            scheduleHotspotRequest(appCtx, ssid, pass, 1200L, gen)
        }

        worker = Thread({ runLoop(host, port, gen) }, "motonav-wifi-stream").apply {
            isDaemon = true
            start()
        }
    }

    /** v48：是否处于 Wi-Fi 推流期（氛围/读秒双发判定）。 */
    val isRunning: Boolean get() = running.get()

    fun sendCommand(cmd: String) {
        if (!running.get() || cmd.isEmpty()) return
        cmdQueue.offer(cmd)
        synchronized(signal) { signal.notify() }
    }

    /** Instant cover art push over Wi-Fi TCP ("CVR\0" + u32 len + raw CVR bytes). */
    fun sendCover(cvrBytes: ByteArray) {
        if (!running.get() || !connected || cvrBytes.isEmpty()) return
        pktQueue.offer(byteArrayOf('C'.code.toByte(), 'V'.code.toByte(), 'R'.code.toByte(), 0) to cvrBytes)
        synchronized(signal) { signal.notify() }
    }

    /** Instant text bitmap push over Wi-Fi TCP ("IMG\0" + u32 len + [slot, wLo, wHi, h, data...]). */
    fun sendTextImage(slot: Int, w: Int, h: Int, data: ByteArray) {
        if (!running.get() || !connected) return
        val payload = ByteArray(4 + data.size)
        payload[0] = (slot and 0xFF).toByte()
        payload[1] = (w and 0xFF).toByte()
        payload[2] = ((w shr 8) and 0xFF).toByte()
        payload[3] = (h and 0xFF).toByte()
        if (data.isNotEmpty()) System.arraycopy(data, 0, payload, 4, data.size)
        pktQueue.offer(byteArrayOf('I'.code.toByte(), 'M'.code.toByte(), 'G'.code.toByte(), 0) to payload)
        synchronized(signal) { signal.notify() }
    }

    fun stop(sendExitCmd: Boolean = true) {
        val gen = generation.get()
        if (sendExitCmd && connected && running.get()) {
            exitGen = gen
            // v28：立即停止推 JPEG 帧，优先把 #WIFI3D,0 完整刷入 TCP 并留足缓冲时间让圆屏读取重启回 BLE
            val latch = CountDownLatch(1)
            exitLatch = latch
            exiting = true
            latestJpeg.set(null)
            sendCommand("#WIFI3D,0")
            val flushed = try { latch.await(650L, TimeUnit.MILLISECONDS) } catch (_: InterruptedException) { false }
            Wifi3DDebug.logEvent("WIFI", "下发 #WIFI3D,0 退出推流 (flushed=$flushed)")
            if (flushed) {
                try { Thread.sleep(180L) } catch (_: InterruptedException) {}
            }
        }
        exiting = false
        exitLatch = null
        generation.incrementAndGet()   // v47：先失效旧会话，再关 socket 解除其阻塞
        if (!running.compareAndSet(true, false)) return
        connected = false
        status = "已停止"
        synchronized(signal) { signal.notifyAll() }
        try { activeSocket?.close() } catch (_: Exception) {}
        activeSocket = null
        worker?.interrupt()
        worker = null
        retryRunnable?.let { mainHandler.removeCallbacks(it) }
        retryRunnable = null
        releaseHotspotNetwork()
        latestJpeg.set(null)
        cmdQueue.clear()
        pktQueue.clear()
    }

    fun offerFrame(jpeg: ByteArray) {
        if (!running.get() || jpeg.isEmpty() || jpeg.size > 65536) return
        latestJpeg.set(jpeg)
        synchronized(signal) { signal.notify() }
    }

    private fun tryBindExistingHotspot(context: Context, ssid: String, pass: String = DEFAULT_PASS, gen: Int = generation.get()): Boolean {
        return try {
            val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            cm = manager
            @Suppress("DEPRECATION")
            val nets = manager.allNetworks
            for (n in nets) {
                val caps = manager.getNetworkCapabilities(n) ?: continue
                if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) continue
                val wi = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) caps.transportInfo as? WifiInfo else null
                val curSsid = wi?.ssid?.trim('"') ?: ""
                if (curSsid == ssid) {
                    boundNetwork = n
                    // v47：复用已有热点也要注册丢失回调，否则热点消失后绑死网络永不恢复
                    registerExistingNetworkCallback(manager, n, context, ssid, pass, gen)
                    status = "已复用圆屏热点 $ssid，正在连 TCP…"
                    Wifi3DDebug.lastWifiEvent = "复用已连热点 $ssid"
                    Wifi3DDebug.logEvent("WIFI", Wifi3DDebug.lastWifiEvent)
                    synchronized(signal) { signal.notifyAll() }
                    return true
                }
            }
            false
        } catch (_: Exception) {
            false
        }
    }

    private fun registerExistingNetworkCallback(
        manager: ConnectivityManager, network: Network,
        context: Context, ssid: String, pass: String, gen: Int
    ) {
        netCallback?.let { old ->
            try { manager.unregisterNetworkCallback(old) } catch (_: Exception) {}
            netCallback = null
        }
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onLost(lost: Network) {
                if (!isCurrent(gen)) return
                if (boundNetwork == lost) {
                    boundNetwork = null
                    connected = false
                    status = "圆屏热点已断开，正在重连…"
                    Wifi3DDebug.logEvent("WIFI", "onLost 复用的圆屏热点断开")
                    try { activeSocket?.close() } catch (_: Exception) {}
                    scheduleHotspotRequest(context, ssid, pass, 2000L, gen)
                }
            }
        }
        netCallback = cb
        try {
            manager.registerNetworkCallback(
                NetworkRequest.Builder()
                    .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                    .build(), cb
            )
        } catch (_: Exception) { netCallback = null }
    }

    private fun scheduleHotspotRequest(context: Context, ssid: String, pass: String, delayMs: Long, gen: Int = generation.get()) {
        retryRunnable?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable {
            if (!isCurrent(gen)) return@Runnable
            if (boundNetwork != null || tryBindExistingHotspot(context, ssid, pass, gen)) return@Runnable
            requestHotspotNetwork(context, ssid, pass, gen)
        }
        retryRunnable = r
        mainHandler.postDelayed(r, delayMs)
    }

    private fun requestHotspotNetwork(context: Context, ssid: String, pass: String, gen: Int = generation.get()) {
        val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        cm = manager
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            status = "Android 10 以下请手动连热点 $ssid"
            Wifi3DDebug.lastWifiEvent = status
            Wifi3DDebug.logEvent("WIFI", status)
            return
        }
        // 清理上一次未完成的回调，防止泄漏
        netCallback?.let { old ->
            try { manager.unregisterNetworkCallback(old) } catch (_: Exception) {}
            netCallback = null
        }
        retryCount++
        status = "正在连接圆屏热点 $ssid（第${retryCount}次）…"
        Wifi3DDebug.lastWifiEvent = "请求热点 $ssid (第${retryCount}次)"
        Wifi3DDebug.logEvent("WIFI", Wifi3DDebug.lastWifiEvent)

        val specifier = WifiNetworkSpecifier.Builder()
            .setSsid(ssid)
            .setWpa2Passphrase(pass)
            .build()
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .setNetworkSpecifier(specifier)
            .build()
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                if (!isCurrent(gen)) return
                boundNetwork = network
                retryCount = 0   // v47：成功后重置重试计数，长会话多次 unavailable 不再永久放弃
                status = "热点已连接，正在连 TCP…"
                Wifi3DDebug.lastWifiEvent = "热点已连接 $ssid"
                Wifi3DDebug.logEvent("WIFI", Wifi3DDebug.lastWifiEvent)
                synchronized(signal) { signal.notifyAll() }
            }
            override fun onUnavailable() {
                if (!isCurrent(gen)) return
                boundNetwork = null
                connected = false
                status = "找不到圆屏热点 $ssid，3秒后重试…"
                Wifi3DDebug.lastWifiEvent = "onUnavailable 找不到热点 $ssid (第${retryCount}次)"
                Wifi3DDebug.logEvent("WIFI", Wifi3DDebug.lastWifiEvent)
                if (isCurrent(gen) && retryCount < 8) {
                    scheduleHotspotRequest(context, ssid, pass, 3000L, gen)
                } else if (isCurrent(gen)) {
                    // v47：连续失败先退避 15s 再重置计数重试，不永久放弃
                    retryCount = 0
                    scheduleHotspotRequest(context, ssid, pass, 15_000L, gen)
                }
            }
            override fun onLost(network: Network) {
                if (!isCurrent(gen)) return
                if (boundNetwork == network) {
                    boundNetwork = null
                    connected = false
                    status = "圆屏热点已断开，正在重连…"
                    Wifi3DDebug.lastWifiEvent = "onLost 圆屏热点断开"
                    Wifi3DDebug.logEvent("WIFI", Wifi3DDebug.lastWifiEvent)
                    try { activeSocket?.close() } catch (_: Exception) {}
                    if (isCurrent(gen)) {
                        scheduleHotspotRequest(context, ssid, pass, 2000L, gen)
                    }
                }
            }
        }
        netCallback = cb
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager.requestNetwork(request, cb, 25_000)
            } else {
                manager.requestNetwork(request, cb)
            }
        } catch (e: Exception) {
            status = "请求热点失败：${e.message}"
            Wifi3DDebug.lastWifiEvent = "requestNetwork异常: ${e.message}"
            Wifi3DDebug.logEvent("WIFI_ERR", Wifi3DDebug.lastWifiEvent)
        }
    }

    private fun releaseHotspotNetwork() {
        val manager = cm
        val cb = netCallback
        cm = null
        netCallback = null
        boundNetwork = null
        if (manager != null && cb != null) {
            try { manager.unregisterNetworkCallback(cb) } catch (_: Exception) {}
        }
    }

    private fun runLoop(host: String, port: Int, gen: Int) {
        val hdr = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN)
        while (isCurrent(gen)) {
            val net = boundNetwork
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && net == null) {
                try { Thread.sleep(200) } catch (_: InterruptedException) { break }
                continue
            }

            var sock: Socket? = null
            try {
                sock = Socket()
                activeSocket = sock
                net?.bindSocket(sock)
                sock.tcpNoDelay = true
                sock.sendBufferSize = 64 * 1024
                sock.soTimeout = 15_000   // v47：读超时，避免 reader 永久阻塞
                sock.connect(InetSocketAddress(host, port), 3000)
                if (!isCurrent(gen)) { try { sock.close() } catch (_: Exception) {}; break }
                val out = BufferedOutputStream(sock.getOutputStream(), 32 * 1024)
                connected = true
                status = "Wi-Fi 推流已连接"
                Wifi3DDebug.wifiConnectCount++
                Wifi3DDebug.lastWifiEvent = "TCP已连接 $host:$port"
                Wifi3DDebug.logEvent("WIFI", Wifi3DDebug.lastWifiEvent)

                // Sync clock + music style/metadata/cover immediately over zero-latency Wi-Fi TCP!
                val nowMs = System.currentTimeMillis()
                val tzOff = java.util.TimeZone.getDefault().getOffset(nowMs) / 1000
                sendCommand("#TIME,${nowMs / 1000L},$tzOff")
                MusicBridge.syncSettings()
                MusicBridge.refresh(true)
                CoverBridge.resendLast()

                // Start full-duplex uplink reader (Round Screen -> Phone, e.g. "T,M,P" / "T,M,N" / "T,M,T")
                val readerSock = sock
                val rxThread = Thread({
                    try {
                        val br = java.io.BufferedReader(java.io.InputStreamReader(readerSock.getInputStream(), Charsets.UTF_8))
                        while (isCurrent(gen) && connected) {
                            val line = br.readLine() ?: break
                            val trim = line.trim()
                            if (trim.startsWith("CAP,PANEL=")) {
                                val side = trim.removePrefix("CAP,PANEL=").toIntOrNull()
                                if (side != null && (side == 320 || side == 360 || side == 466)) {
                                    if (panelSide != side) {
                                        panelSide = side
                                        Wifi3DDebug.lastWifiEvent = "圆屏面板 ${side}px"
                                        Wifi3DDebug.logEvent("WIFI", "圆屏面板 ${side}px，自动切换推流分辨率")
                                        onPanelSide?.invoke(side)
                                    }
                                }
                                continue
                            }
                            val p = trim.split(",")
                            if (p.size >= 3 && p[0] == "T" && p[1] == "M") {
                                Wifi3DDebug.logEvent("MUSIC", "Wi-Fi上行触控 ${p[2]}")
                                MusicBridge.onScreenEvent(p[2], p.drop(3).joinToString(","))
                            } else if (p.size >= 2 && p[0] == "T") {
                                CallWatcher.onScreenTouch(p)
                            }
                        }
                    } catch (_: Exception) {}
                }, "motonav-wifi-rx").apply { isDaemon = true; start() }

                var framesInSec = 0
                var bytesInSec = 0
                var statAt = SystemClock.elapsedRealtime()

                while (isCurrent(gen)) {
                    // Flush any queued text commands first
                    while (true) {
                        val cmd = cmdQueue.poll() ?: break
                        val bytes = cmd.toByteArray(Charsets.UTF_8)
                        hdr.clear()
                        hdr.put('C'.code.toByte()).put('M'.code.toByte()).put('D'.code.toByte()).put(0)
                        hdr.putInt(bytes.size)
                        out.write(hdr.array(), 0, 8)
                        out.write(bytes)
                        out.flush()
                        if (cmd == "#WIFI3D,0" && exitGen == gen) {
                            exitLatch?.countDown()
                        }
                    }
                    if (exiting) {
                        try { Thread.sleep(40) } catch (_: InterruptedException) { break }
                        continue
                    }
                    // Flush any instant cover ("CVR\0") or text bitmap ("IMG\0") packets
                    while (true) {
                        val pkt = pktQueue.poll() ?: break
                        hdr.clear()
                        hdr.put(pkt.first, 0, 4)
                        hdr.putInt(pkt.second.size)
                        out.write(hdr.array(), 0, 8)
                        out.write(pkt.second)
                        out.flush()
                    }

                    var frame = latestJpeg.getAndSet(null)
                    if (frame == null) {
                        synchronized(signal) {
                            frame = latestJpeg.getAndSet(null)
                            if (frame == null && cmdQueue.isEmpty() && pktQueue.isEmpty() && isCurrent(gen)) {
                                signal.wait(150)
                            }
                        }
                        frame = frame ?: latestJpeg.getAndSet(null)
                        if (frame == null) continue
                    }

                    val data = frame!!
                    hdr.clear()
                    hdr.put('M'.code.toByte()).put('J'.code.toByte()).put('0'.code.toByte()).put('1'.code.toByte())
                    hdr.putInt(data.size)
                    out.write(hdr.array(), 0, 8)
                    out.write(data)
                    out.flush()

                    framesInSec++
                    bytesInSec += data.size
                    Wifi3DDebug.totalFramesSent++
                    val now = SystemClock.elapsedRealtime()
                    if (now - statAt >= 1000L) {
                        sentFps = framesInSec
                        sentKbps = bytesInSec / 1024
                        framesInSec = 0
                        bytesInSec = 0
                        statAt = now
                    }
                }
            } catch (e: Exception) {
                if (!isCurrent(gen)) break
                connected = false
                sentFps = 0
                sentKbps = 0
                Wifi3DDebug.wifiDisconnectCount++
                Wifi3DDebug.lastWifiEvent = "TCP断开: ${e.javaClass.simpleName}: ${e.message}"
                Wifi3DDebug.logEvent("WIFI", Wifi3DDebug.lastWifiEvent)
                if (isCurrent(gen)) {
                    status = "推流重连中：${e.javaClass.simpleName}"
                    try { Thread.sleep(500) } catch (_: InterruptedException) { break }
                }
            } finally {
                if (isCurrent(gen)) connected = false
                if (activeSocket === sock) activeSocket = null
                try { sock?.close() } catch (_: Exception) {}
            }
        }
    }
}
