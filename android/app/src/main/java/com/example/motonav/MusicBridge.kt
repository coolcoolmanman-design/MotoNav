package com.example.motonav

import android.content.ComponentName
import android.content.Context
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.KeyEvent

/**
 * 通过系统媒体会话同步歌曲、歌词、封面样式、遥控播放（不传输音频）。
 * 支持 BLE 待机与 Wi-Fi 3D 推流双通道：Wi-Fi 期间切歌封面/歌名/歌词毫秒级零延迟！
 */
object MusicBridge {
    val STYLE_NAMES = listOf(
        "原版·冷雾银",
        "封面轮播",
        "柔光立体",
        "歌词主导",
        "极简仪表",
        "全屏转动封面",
        "黑胶唱片",
        "封面流 Cover Flow"
    )
    val BG_NAMES = listOf(
        "关闭（纯色底）",
        "放大虚化",
        "色块马赛克",
        "双色海报"
    )

    private val handler = Handler(Looper.getMainLooper())
    private var ctx: Context? = null
    private var controllers = emptyList<MediaController>()
    private var current: MediaController? = null
    private var lastText = ""
    private var lastLyric = ""
    private var lastState = ""
    @Volatile var info = "等待圆屏音乐操作"
    private var operation = 0

    @Volatile var musicStyle: Int = 6       // 默认「黑胶唱片」或用户选择
        private set
    @Volatile var musicBgMode: Int = 1      // 默认「放大虚化」
        private set
    @Volatile var lyricsOn: Boolean = true
        private set
    @Volatile var coverSpin: Boolean = true
        private set
    @Volatile var liveLyricLine: String = ""

    private val callback = object : MediaController.Callback() {
        override fun onMetadataChanged(metadata: MediaMetadata?) { publish() }
        override fun onPlaybackStateChanged(state: PlaybackState?) { publish() }
        override fun onSessionDestroyed() { refresh() }
    }

    private fun prefs() = ctx?.getSharedPreferences("music_ui", Context.MODE_PRIVATE)

    @Volatile private var polling = false
    private val pollRunnable = object : Runnable {
        override fun run() {
            if (!polling) return
            // v47：无 BLE/Wi-Fi 连接时不轮询、不写回放缓存
            if (BleLink.isConnected || WifiStreamLink.connected) refresh()
            handler.postDelayed(this, 1500)
        }
    }

    fun init(context: Context) {
        if (ctx == null) ctx = context.applicationContext
        prefs()?.let { p ->
            musicStyle = p.getInt("music_style", 6).coerceIn(0, STYLE_NAMES.lastIndex)
            musicBgMode = p.getInt("music_bg_mode", 1).coerceIn(0, BG_NAMES.lastIndex)
            lyricsOn = p.getBoolean("music_lyrics", true)
            coverSpin = p.getBoolean("cover_spin", true)
        }
        if (!polling) {
            polling = true
            handler.post(pollRunnable)
        }
    }

    /** v47：服务销毁时停轮询并注销媒体会话回调。 */
    fun stop() {
        polling = false
        handler.removeCallbacks(pollRunnable)
        controllers.forEach { try { it.unregisterCallback(callback) } catch (_: Exception) {} }
        controllers = emptyList()
        current = null
    }

    fun setMusicStyle(id: Int) {
        musicStyle = id.coerceIn(0, STYLE_NAMES.lastIndex)
        prefs()?.edit()?.putInt("music_style", musicStyle)?.apply()
        sendCmd("#MS,$musicStyle")
    }

    fun setMusicBgMode(mode: Int) {
        musicBgMode = mode.coerceIn(0, BG_NAMES.lastIndex)
        prefs()?.edit()?.putInt("music_bg_mode", musicBgMode)?.apply()
        sendCmd("#MBG,$musicBgMode")
    }

    fun setLyricsOn(on: Boolean) {
        lyricsOn = on
        prefs()?.edit()?.putBoolean("music_lyrics", lyricsOn)?.apply()
        sendCmd(if (lyricsOn) "#ML,1" else "#ML,0")
        if (!lyricsOn) sendSlotImage(12, "") else refresh(true)
    }

    fun setCoverSpin(on: Boolean) {
        coverSpin = on
        prefs()?.edit()?.putBoolean("cover_spin", coverSpin)?.apply()
        sendCmd(if (coverSpin) "#RC,1" else "#RC,0")
    }

    /** 连接建立（BLE 或 Wi-Fi TCP）时一次性同步所有音乐显示偏好。 */
    fun syncSettings() {
        sendCmd("#MS,$musicStyle")
        sendCmd("#MBG,$musicBgMode")
        sendCmd(if (lyricsOn) "#ML,1" else "#ML,0")
        sendCmd(if (coverSpin) "#RC,1" else "#RC,0")
    }

    /** 通知栏实时歌词回调（网易云/QQ音乐/酷狗状态栏歌词）。 */
    fun onLyricNotification(line: String) {
        val clean = line.trim().take(80)
        if (clean.isEmpty() || clean == liveLyricLine) return
        liveLyricLine = clean
        if (lyricsOn) {
            handler.post {
                if (lastLyric != clean) {
                    lastLyric = clean
                    sendSlotImage(12, clean, 22f)
                }
            }
        }
    }

    private fun sendCmd(msg: String) {
        BleLink.send(msg)
        if (WifiStreamLink.connected) WifiStreamLink.sendCommand(msg)
    }

    private fun sendEvent(msg: String) {
        BleLink.sendEvent(msg)
        if (WifiStreamLink.connected) WifiStreamLink.sendCommand(msg)
    }

    private fun sendSlotImage(slot: Int, text: String, sizePx: Float = 24f) {
        val img = if (text.isBlank()) null else TextImage.render(text.take(200), 360, sizePx)
        val w = img?.w ?: 0
        val h = img?.h ?: 0
        val data = img?.data ?: byteArrayOf()
        if (WifiStreamLink.connected) WifiStreamLink.sendTextImage(slot, w, h, data)
        BleLink.sendImage(slot, w, h, data)
    }

    fun refresh(force: Boolean = false) {
        if (Looper.myLooper() != Looper.getMainLooper()) { handler.post { refresh(force) }; return }
        val c = ctx ?: return
        val next = if (!AmapProbe.notifEnabled(c)) emptyList() else try {
            val msm = c.getSystemService(Context.MEDIA_SESSION_SERVICE) as MediaSessionManager
            msm.getActiveSessions(ComponentName(c, AmapNotifyListener::class.java)).filter { it.packageName != c.packageName }
        } catch (_: SecurityException) { emptyList() }
        if (controllers.map { it.sessionToken } != next.map { it.sessionToken }) {
            controllers.forEach { try { it.unregisterCallback(callback) } catch (_: Exception) {} }
            controllers = next
            controllers.forEach { try { it.registerCallback(callback, handler) } catch (_: Exception) {} }
        }
        publish(force)
    }

    private fun publish(force: Boolean = false) {
        val c = ctx ?: return
        current = controllers.firstOrNull { it.playbackState?.state == PlaybackState.STATE_PLAYING }
            ?: controllers.firstOrNull { it.sessionToken == current?.sessionToken } ?: controllers.firstOrNull()
        val mc = current
        val meta = mc?.metadata
        val title = meta?.getString(MediaMetadata.METADATA_KEY_TITLE)?.takeIf { it.isNotBlank() }
            ?: meta?.getString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE)?.takeIf { it.isNotBlank() }
            ?: if (mc != null) "未知歌曲" else if (AmapProbe.notifEnabled(c)) "暂无音乐播放" else "请开启 MotoNav 通知使用权"
        val artist = meta?.getString(MediaMetadata.METADATA_KEY_ARTIST)?.takeIf { it.isNotBlank() }
            ?: meta?.getString(MediaMetadata.METADATA_KEY_ALBUM_ARTIST)?.takeIf { it.isNotBlank() } ?: ""
        val album = meta?.getString(MediaMetadata.METADATA_KEY_ALBUM)?.takeIf { it.isNotBlank() } ?: ""
        val state = mc?.playbackState
        val playing = state?.state == PlaybackState.STATE_PLAYING
        val mask = if (mc != null) 7 else 0
        val status = "#Z,${if (mc != null) 1 else 0},${if (playing) 1 else 0},$mask"
        if (force || lastText != "$title\n$artist") {
            lastText = "$title\n$artist"
            sendSlotImage(5, title, 32f)
            sendSlotImage(6, artist, 24f)
            CoverBridge.push(c, mc?.packageName, meta)
            if (lyricsOn) {
                val lyric = liveLyricLine.ifBlank {
                    listOf(album, artist).filter { it.isNotBlank() }.joinToString(" · ")
                }
                if (force || lastLyric != lyric) {
                    lastLyric = lyric
                    sendSlotImage(12, lyric, 22f)
                }
            }
        }
        if (force || lastState != status) { lastState = status; sendCmd(status) }
    }

    private fun track(mc: MediaController): String {
        val m = mc.metadata
        return listOf(MediaMetadata.METADATA_KEY_MEDIA_ID, MediaMetadata.METADATA_KEY_TITLE,
            MediaMetadata.METADATA_KEY_ARTIST, MediaMetadata.METADATA_KEY_ALBUM).joinToString("|") { m?.getString(it) ?: "" }
    }

    fun onScreenEvent(action: String, touchInfo: String = "") {
        handler.post {
            if (action == "H") { info = "触摸未命中按钮：$touchInfo"; return@post }
            refresh(action == "Q")
            if (action == "Q") return@post
            if (action !in listOf("P", "N", "T")) return@post
            val mc = current
            if (mc == null) { info = "收到 $action，但没有可控制的播放器"; sendEvent("#ZACK,5"); return@post }
            val beforeTrack = track(mc)
            val beforePosition = mc.playbackState?.position ?: -1L
            val beforePlaying = mc.playbackState?.state == PlaybackState.STATE_PLAYING
            val op = ++operation
            val name = when (action) { "P" -> "上一首"; "N" -> "下一首"; else -> "播放/暂停" }
            info = "收到$name · ${mc.packageName} · 触摸 $touchInfo"
            sendEvent("#ZACK,2")
            try {
                val code = when (action) {
                    "P" -> KeyEvent.KEYCODE_MEDIA_PREVIOUS
                    "N" -> KeyEvent.KEYCODE_MEDIA_NEXT
                    else -> KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
                }
                val now = SystemClock.uptimeMillis()
                val down = mc.dispatchMediaButtonEvent(KeyEvent(now, now, KeyEvent.ACTION_DOWN, code, 0))
                val up = mc.dispatchMediaButtonEvent(KeyEvent(now, SystemClock.uptimeMillis(), KeyEvent.ACTION_UP, code, 0))
                if (!down && !up) {
                    when (action) {
                        "P" -> mc.transportControls.skipToPrevious()
                        "N" -> mc.transportControls.skipToNext()
                        "T" -> if (beforePlaying) mc.transportControls.pause() else mc.transportControls.play()
                    }
                    info += " · 会话控制"
                } else info += " · 媒体按键"
                fun check(attempt: Int) {
                    if (operation != op) return
                    val after = mc.playbackState
                    val changed = if (action == "T")
                        after != null && (if (beforePlaying) (after.state == PlaybackState.STATE_PAUSED || after.state == PlaybackState.STATE_STOPPED) else after.state == PlaybackState.STATE_PLAYING)
                    else track(mc) != beforeTrack ||
                        (beforePosition > 2000 && after != null && after.position >= 0 && after.position < beforePosition - 1500)
                    if (changed) {
                        info += " · 播放器已响应"
                        sendEvent("#ZACK,3")
                        refresh(true)
                    } else if (attempt < 5) handler.postDelayed({ check(attempt + 1) }, 300)
                    else {
                        info += " · 已发送，但未收到播放器状态变化"
                        sendEvent("#ZACK,4")
                        refresh(true)
                    }
                }
                handler.postDelayed({ check(0) }, 300)
            } catch (e: Exception) {
                info += " · 控制失败：${e.javaClass.simpleName}"
                sendEvent("#ZACK,4")
                refresh(true)
            }
        }
    }
}
