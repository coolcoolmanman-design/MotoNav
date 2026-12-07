package com.example.motonav

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.SystemClock
import java.io.BufferedOutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicBoolean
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

    private val running = AtomicBoolean(false)
    private val latestJpeg = AtomicReference<ByteArray?>(null)
    private val cmdQueue = ConcurrentLinkedQueue<String>()
    private val pktQueue = ConcurrentLinkedQueue<Pair<ByteArray, ByteArray>>()
    private val signal = Object()

    private var cm: ConnectivityManager? = null
    private var netCallback: ConnectivityManager.NetworkCallback? = null
    @Volatile private var boundNetwork: Network? = null
    private var worker: Thread? = null

    fun start(
        context: Context,
        ssid: String = DEFAULT_SSID,
        pass: String = DEFAULT_PASS,
        host: String = DEFAULT_HOST,
        port: Int = DEFAULT_PORT
    ) {
        if (!running.compareAndSet(false, true)) return
        cmdQueue.clear()
        pktQueue.clear()
        latestJpeg.set(null)
        val appCtx = context.applicationContext
        status = "正在连接圆屏热点 $ssid…"
        requestHotspotNetwork(appCtx, ssid, pass)

        worker = Thread({ runLoop(host, port) }, "motonav-wifi-stream").apply {
            isDaemon = true
            start()
        }
    }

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
        if (sendExitCmd && connected) {
            sendCommand("#WIFI3D,0")
            try { Thread.sleep(120) } catch (_: InterruptedException) {}
        }
        if (!running.compareAndSet(true, false)) return
        connected = false
        status = "已停止"
        synchronized(signal) { signal.notifyAll() }
        worker?.interrupt()
        worker = null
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

    private fun requestHotspotNetwork(context: Context, ssid: String, pass: String) {
        val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        cm = manager
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            status = "Android 10 以下请手动连热点 $ssid"
            return
        }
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
                boundNetwork = network
                status = "热点已连接，正在连 TCP…"
                synchronized(signal) { signal.notifyAll() }
            }
            override fun onUnavailable() {
                boundNetwork = null
                connected = false
                status = "找不到圆屏热点 $ssid"
            }
            override fun onLost(network: Network) {
                if (boundNetwork == network) {
                    boundNetwork = null
                    connected = false
                    status = "圆屏热点已断开，等待重连…"
                }
            }
        }
        netCallback = cb
        try {
            manager.requestNetwork(request, cb)
        } catch (e: Exception) {
            status = "请求热点失败：${e.message}"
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

    private fun runLoop(host: String, port: Int) {
        val hdr = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN)
        while (running.get()) {
            val net = boundNetwork
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && net == null) {
                try { Thread.sleep(200) } catch (_: InterruptedException) { break }
                continue
            }

            var sock: Socket? = null
            try {
                sock = Socket()
                net?.bindSocket(sock)
                sock.tcpNoDelay = true
                sock.sendBufferSize = 64 * 1024
                sock.connect(InetSocketAddress(host, port), 3000)
                val out = BufferedOutputStream(sock.getOutputStream(), 32 * 1024)
                connected = true
                status = "Wi-Fi 推流已连接"
                Wifi3DDebug.wifiConnectCount++
                Wifi3DDebug.lastWifiEvent = "TCP已连接 $host:$port"
                Wifi3DDebug.logEvent("WIFI", Wifi3DDebug.lastWifiEvent)

                // Sync music style/metadata/cover immediately over zero-latency Wi-Fi TCP!
                MusicBridge.syncSettings()
                MusicBridge.refresh(true)
                CoverBridge.resendLast()

                // Start full-duplex uplink reader (Round Screen -> Phone, e.g. "T,M,P" / "T,M,N" / "T,M,T")
                val readerSock = sock
                val rxThread = Thread({
                    try {
                        val br = java.io.BufferedReader(java.io.InputStreamReader(readerSock.getInputStream(), Charsets.UTF_8))
                        while (running.get() && connected) {
                            val line = br.readLine() ?: break
                            val p = line.trim().split(",")
                            if (p.size >= 3 && p[0] == "T" && p[1] == "M") {
                                MusicBridge.onScreenEvent(p[2], p.drop(3).joinToString(","))
                            }
                        }
                    } catch (_: Exception) {}
                }, "motonav-wifi-rx").apply { isDaemon = true; start() }

                var framesInSec = 0
                var bytesInSec = 0
                var statAt = SystemClock.elapsedRealtime()

                while (running.get()) {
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
                            if (frame == null && cmdQueue.isEmpty() && pktQueue.isEmpty() && running.get()) {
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
                connected = false
                sentFps = 0
                sentKbps = 0
                Wifi3DDebug.wifiDisconnectCount++
                Wifi3DDebug.lastWifiEvent = "TCP断开: ${e.javaClass.simpleName}: ${e.message}"
                Wifi3DDebug.logEvent("WIFI", Wifi3DDebug.lastWifiEvent)
                if (running.get()) {
                    status = "推流重连中：${e.javaClass.simpleName}"
                    try { Thread.sleep(500) } catch (_: InterruptedException) { break }
                }
            } finally {
                connected = false
                try { sock?.close() } catch (_: Exception) {}
            }
        }
    }
}
