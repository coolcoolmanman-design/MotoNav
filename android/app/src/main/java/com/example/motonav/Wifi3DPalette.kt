package com.example.motonav

import android.content.Context
import android.graphics.Color
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Paint
import com.amap.api.maps.AMap

/**
 * v33: 5 genuinely distinct, high-contrast 3D visual styles for the Wi-Fi 3D round-screen minimap
 * (Day and Night can each choose a different style independently):
 * 0. 冰川立体（高反差冷调）: MAP_TYPE_NORMAL + 1.22x day / 1.52x night contrast, crisp 3D building shadows + ice-cyan HUD
 * 1. 晴空暖灰（Apple 质感）: MAP_TYPE_NORMAL neutral warm daylight / deep indigo night + Apple-blue HUD
 * 2. 极光透视（极简立体）: Slate-pressed ground so 3D white buildings & roads float boldly + aurora-cyan HUD
 * 3. 暗夜黑金（运动仪表）: Forced AMap NIGHT all-day + OLED carbon black + amber-gold HUD/car/arc
 * 4. 实景卫星 3D（航拍实景）: AMap SATELLITE aerial imagery + high-contrast pure-black HUD + 1.22x bold route
 *
 * AMap 5-state traffic route colors (green/yellow/red/dark-red/blue) stay consistent across all 5 styles.
 *
 * v35: 白天矢量 3D 样式必须用 MAP_TYPE_NORMAL（不能用 MAP_TYPE_NAVI）——
 * MAP_TYPE_NAVI 的 3D 楼块只在路口放大级 zoom≥18 才渲染，常速导航 zoom≈17 整屏无楼块；
 * 且 showBuildings() 只对 MAP_TYPE_NORMAL 生效。高反差矩阵仍照常生效。
 */
object Wifi3DPalette {
    data class ThemeSpec(
        val mapType: Int,
        val mapMatrix: FloatArray,
        val traveledColor: Int,
        val routeOutlineColor: Int,
        val routeWidthScale: Float,
        val carFill: Int,
        val carStroke: Int,
        val accentCore: Int,
        val accentGlow: Int,
        val badgeFill: Int,
        val badgeStroke: Int,
        val topScrimColors: IntArray,
        val botScrimColors: IntArray,
        val cardBg: Int,
        val laneStripBg: Int,
        val subTextColor: Int
    ) {
        fun makeMapPaint(): Paint = Paint().apply {
            colorFilter = ColorMatrixColorFilter(ColorMatrix(mapMatrix))
        }
    }

    data class PaletteEntry(
        val id: Int,
        val name: String,
        val subtitle: String,
        val day: ThemeSpec,
        val night: ThemeSpec
    )

    private const val PREFS = "motonav"
    private const val KEY_DAY = "wifi3d_palette_day"
    private const val KEY_NIGHT = "wifi3d_palette_night"
    private const val KEY_VER = "wifi3d_palette_ver"
    private const val PALETTE_VER = 33

    @Volatile var dayIndex: Int = 0
        private set
    @Volatile var nightIndex: Int = 0
        private set
    @Volatile private var loaded = false

    val ENTRIES: List<PaletteEntry> = listOf(
        // 0. 冰川立体（高反差冷调矢量）
        PaletteEntry(
            id = 0,
            name = "冰川立体（高反差冷调）",
            subtitle = "白天冷灰立体白模 / 夜间冰蓝轮廓",
            day = ThemeSpec(
                mapType = AMap.MAP_TYPE_NORMAL,
                // 1.22x mid-tone contrast lift + balanced cool ground drop -> crisp building roofs & shaded walls
                mapMatrix = floatArrayOf(
                    1.18f, 0.00f, 0.00f, 0f, -38f,
                    0.00f, 1.22f, 0.02f, 0f, -32f,
                    0.00f, 0.04f, 1.26f, 0f, -22f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF7D8E9C.toInt(),
                routeOutlineColor = 0xD80A1E2A.toInt(),
                routeWidthScale = 1.04f,
                carFill = 0xFF0A84FF.toInt(),
                carStroke = Color.WHITE,
                accentCore = 0xFF35E0F5.toInt(),
                accentGlow = 0x5820D4EC,
                badgeFill = 0xD008202E.toInt(),
                badgeStroke = 0xD886E6F7.toInt(),
                topScrimColors = intArrayOf(0xEB062230.toInt(), 0xA80A3244.toInt(), 0x340A3244, 0x000A3244),
                botScrimColors = intArrayOf(0x00062230, 0x76062230, 0xD4051C28.toInt(), 0xF503121C.toInt()),
                cardBg = 0xEE08202E.toInt(),
                laneStripBg = 0xF2051822.toInt(),
                subTextColor = 0xE6C8F4FF.toInt()
            ),
            night = ThemeSpec(
                mapType = AMap.MAP_TYPE_NIGHT,
                // 1.52x contrast lift without crushing buildings into black -> luminous ice-blue 3D building silhouettes
                mapMatrix = floatArrayOf(
                    1.34f, 0.00f, 0.00f, 0f, -16f,
                    0.00f, 1.48f, 0.04f, 0f, -12f,
                    0.00f, 0.08f, 1.58f, 0f,  -4f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF3E505E.toInt(),
                routeOutlineColor = 0xE8000000.toInt(),
                routeWidthScale = 1.04f,
                carFill = Color.WHITE,
                carStroke = 0xFF2CE6FF.toInt(),
                accentCore = 0xFF35E0F5.toInt(),
                accentGlow = 0x5C00D2EB,
                badgeFill = 0xE0061018.toInt(),
                badgeStroke = 0xCC5CD8F2.toInt(),
                topScrimColors = intArrayOf(0xF602060B.toInt(), 0xC0040C14.toInt(), 0x3E040C14, 0x00040C14),
                botScrimColors = intArrayOf(0x0002060B, 0x8202080E.toInt(), 0xE202060B.toInt(), 0xFA010408.toInt()),
                cardBg = 0xF2050D14.toInt(),
                laneStripBg = 0xF503080D.toInt(),
                subTextColor = 0xE2C4F4FF.toInt()
            )
        ),

        // 1. 晴空暖灰（Apple Maps 清爽质感）
        PaletteEntry(
            id = 1,
            name = "晴空暖灰（Apple 质感）",
            subtitle = "白天自然暖灰立体 / 夜间深靛蓝轮廓",
            day = ThemeSpec(
                mapType = AMap.MAP_TYPE_NORMAL,
                // Neutral warm-gray daylight contrast: zero cyan tint, sculpted warm-gray walls & pure white roads
                mapMatrix = floatArrayOf(
                    1.26f, 0.00f, 0.00f, 0f, -40f,
                    0.00f, 1.25f, 0.00f, 0f, -39f,
                    0.00f, 0.00f, 1.23f, 0f, -38f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF838C96.toInt(),
                routeOutlineColor = 0xD8121B28.toInt(),
                routeWidthScale = 1.04f,
                carFill = 0xFF007AFF.toInt(),
                carStroke = Color.WHITE,
                accentCore = 0xFF4DA3FF.toInt(),
                accentGlow = 0x58007AFF,
                badgeFill = 0xD20E1826.toInt(),
                badgeStroke = 0xCCA8CEFF.toInt(),
                topScrimColors = intArrayOf(0xE80E1826.toInt(), 0xA0122032.toInt(), 0x30122032, 0x00122032),
                botScrimColors = intArrayOf(0x000E1826, 0x740C1624, 0xD40C1624.toInt(), 0xF5080E18.toInt()),
                cardBg = 0xEE0E1826.toInt(),
                laneStripBg = 0xF20A121E.toInt(),
                subTextColor = 0xE6D8EAFF.toInt()
            ),
            night = ThemeSpec(
                mapType = AMap.MAP_TYPE_NIGHT,
                // Deep indigo night with crisp silver-blue 3D building visibility
                mapMatrix = floatArrayOf(
                    1.38f, 0.02f, 0.00f, 0f, -10f,
                    0.00f, 1.40f, 0.02f, 0f, -10f,
                    0.02f, 0.04f, 1.54f, 0f,  -2f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF424D62.toInt(),
                routeOutlineColor = 0xEA050812.toInt(),
                routeWidthScale = 1.04f,
                carFill = Color.WHITE,
                carStroke = 0xFF4DA3FF.toInt(),
                accentCore = 0xFF5EB0FF.toInt(),
                accentGlow = 0x5A4DA3FF,
                badgeFill = 0xE20A101C.toInt(),
                badgeStroke = 0xC47AB2FF.toInt(),
                topScrimColors = intArrayOf(0xF6060912.toInt(), 0xBC0A0F1C.toInt(), 0x3C0A0F1C, 0x000A0F1C),
                botScrimColors = intArrayOf(0x00060912, 0x80060A14.toInt(), 0xE2060A14.toInt(), 0xFA04060C.toInt()),
                cardBg = 0xF20A101C.toInt(),
                laneStripBg = 0xF5060A14.toInt(),
                subTextColor = 0xE2D0E4FF.toInt()
            )
        ),

        // 2. 极光透视（高德车机极简立体）
        PaletteEntry(
            id = 2,
            name = "极光透视（极简立体）",
            subtitle = "白天石板灰浮雕楼群 / 夜间深钴极光轮廓",
            day = ThemeSpec(
                mapType = AMap.MAP_TYPE_NORMAL,
                // Pressed slate-gray ground + strong 1.34x contrast makes white roads & 3D buildings pop dramatically
                mapMatrix = floatArrayOf(
                    1.28f, 0.00f, 0.00f, 0f, -58f,
                    0.00f, 1.32f, 0.02f, 0f, -52f,
                    0.00f, 0.04f, 1.38f, 0f, -44f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF6B7F90.toInt(),
                routeOutlineColor = 0xE0061622.toInt(),
                routeWidthScale = 1.06f,
                carFill = 0xFF00D4FF.toInt(),
                carStroke = Color.WHITE,
                accentCore = 0xFF00E5FF.toInt(),
                accentGlow = 0x6000E5FF,
                badgeFill = 0xD8061824.toInt(),
                badgeStroke = 0xD400E5FF.toInt(),
                topScrimColors = intArrayOf(0xF0041824.toInt(), 0xAE082636.toInt(), 0x36082636, 0x00082636),
                botScrimColors = intArrayOf(0x00041824, 0x7A041622, 0xD8041622.toInt(), 0xF6020E16.toInt()),
                cardBg = 0xF0061824.toInt(),
                laneStripBg = 0xF404121B.toInt(),
                subTextColor = 0xE6C6F8FF.toInt()
            ),
            night = ThemeSpec(
                mapType = AMap.MAP_TYPE_NIGHT,
                // Deep cobalt midnight + boosted cyan-teal building roofs for maximum 3D spatial depth
                mapMatrix = floatArrayOf(
                    1.26f, 0.00f, 0.00f, 0f, -18f,
                    0.00f, 1.56f, 0.06f, 0f, -10f,
                    0.00f, 0.10f, 1.68f, 0f,  -2f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF334B5E.toInt(),
                routeOutlineColor = 0xEE000000.toInt(),
                routeWidthScale = 1.06f,
                carFill = 0xFF00E5FF.toInt(),
                carStroke = Color.WHITE,
                accentCore = 0xFF00E5FF.toInt(),
                accentGlow = 0x6400E5FF,
                badgeFill = 0xE4040E18.toInt(),
                badgeStroke = 0xD400E5FF.toInt(),
                topScrimColors = intArrayOf(0xF602060C.toInt(), 0xC2040C16.toInt(), 0x40040C16, 0x00040C16),
                botScrimColors = intArrayOf(0x0002060C, 0x86020810.toInt(), 0xE6020810.toInt(), 0xFC010408.toInt()),
                cardBg = 0xF2040E18.toInt(),
                laneStripBg = 0xF6020810.toInt(),
                subTextColor = 0xE6BEF8FF.toInt()
            )
        ),

        // 3. 暗夜黑金（全天深色运动仪表）
        PaletteEntry(
            id = 3,
            name = "暗夜黑金（运动仪表）",
            subtitle = "全天深炭纯黑底 + 琥珀金仪表",
            day = ThemeSpec(
                mapType = AMap.MAP_TYPE_NIGHT,
                mapMatrix = floatArrayOf(
                    0.80f, 0.36f, 0.08f, 0f, -18f,
                    0.34f, 0.72f, 0.06f, 0f, -18f,
                    0.18f, 0.24f, 0.44f, 0f, -22f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF3D3A34.toInt(),
                routeOutlineColor = 0xE6080808.toInt(),
                routeWidthScale = 1.08f,
                carFill = 0xFFF5BA18.toInt(),
                carStroke = Color.BLACK,
                accentCore = 0xFFFFC233.toInt(),
                accentGlow = 0x5CF2B705,
                badgeFill = 0xE20E0D0A.toInt(),
                badgeStroke = 0xCCF2B705.toInt(),
                topScrimColors = intArrayOf(0xF60A0906.toInt(), 0xC6100E0A.toInt(), 0x4014120C, 0x0014120C),
                botScrimColors = intArrayOf(0x000A0906, 0x860A0906.toInt(), 0xE4080705.toInt(), 0xFA040403.toInt()),
                cardBg = 0xF20E0D0A.toInt(),
                laneStripBg = 0xF5090806.toInt(),
                subTextColor = 0xE6FFE29E.toInt()
            ),
            night = ThemeSpec(
                mapType = AMap.MAP_TYPE_NIGHT,
                mapMatrix = floatArrayOf(
                    0.72f, 0.34f, 0.08f, 0f, -28f,
                    0.30f, 0.64f, 0.06f, 0f, -28f,
                    0.16f, 0.22f, 0.38f, 0f, -30f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF322F2A.toInt(),
                routeOutlineColor = 0xEC000000.toInt(),
                routeWidthScale = 1.08f,
                carFill = 0xFFF5BA18.toInt(),
                carStroke = Color.BLACK,
                accentCore = 0xFFFFC233.toInt(),
                accentGlow = 0x58F2B705,
                badgeFill = 0xEA0A0907.toInt(),
                badgeStroke = 0xC0D9A520.toInt(),
                topScrimColors = intArrayOf(0xFC040403.toInt(), 0xD0090806.toInt(), 0x440C0B08, 0x000C0B08),
                botScrimColors = intArrayOf(0x00040403, 0x8C040403.toInt(), 0xEC030302.toInt(), 0xFC000000.toInt()),
                cardBg = 0xF40A0907.toInt(),
                laneStripBg = 0xF8060504.toInt(),
                subTextColor = 0xE6E5CB88.toInt()
            )
        ),

        // 4. 实景卫星 3D（高德航拍实景）
        PaletteEntry(
            id = 4,
            name = "实景卫星 3D（航拍实景）",
            subtitle = "真实卫星航拍底图 + 高对比纯黑 HUD",
            day = ThemeSpec(
                mapType = AMap.MAP_TYPE_SATELLITE,
                mapMatrix = floatArrayOf(
                    1.08f, 0.00f, 0.00f, 0f, -6f,
                    0.00f, 1.08f, 0.00f, 0f, -6f,
                    0.00f, 0.00f, 1.08f, 0f, -6f,
                    0.00f, 0.00f, 0.00f, 1f,  0f
                ),
                traveledColor = 0xFF7E868C.toInt(),
                routeOutlineColor = 0xEC000000.toInt(),
                routeWidthScale = 1.22f,
                carFill = 0xFF007AFF.toInt(),
                carStroke = Color.WHITE,
                accentCore = 0xFF4DA3FF.toInt(),
                accentGlow = 0x60007AFF,
                badgeFill = 0xDE000000.toInt(),
                badgeStroke = 0xCCFFFFFF.toInt(),
                topScrimColors = intArrayOf(0xF0000000.toInt(), 0xBA000000.toInt(), 0x3C000000, 0x00000000),
                botScrimColors = intArrayOf(0x00000000, 0x84000000.toInt(), 0xE0000000.toInt(), 0xF8000000.toInt()),
                cardBg = 0xF0000000.toInt(),
                laneStripBg = 0xF4000000.toInt(),
                subTextColor = 0xE6E0E8F0.toInt()
            ),
            night = ThemeSpec(
                mapType = AMap.MAP_TYPE_SATELLITE,
                mapMatrix = floatArrayOf(
                    0.64f, 0.00f, 0.00f, 0f, -14f,
                    0.00f, 0.66f, 0.00f, 0f, -14f,
                    0.00f, 0.00f, 0.72f, 0f, -12f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF4D5459.toInt(),
                routeOutlineColor = 0xF2000000.toInt(),
                routeWidthScale = 1.22f,
                carFill = Color.WHITE,
                carStroke = 0xFF007AFF.toInt(),
                accentCore = 0xFF4DA3FF.toInt(),
                accentGlow = 0x604DA3FF,
                badgeFill = 0xE8000000.toInt(),
                badgeStroke = 0xB8C2D6EE.toInt(),
                topScrimColors = intArrayOf(0xFA000000.toInt(), 0xCC000000.toInt(), 0x44000000, 0x00000000),
                botScrimColors = intArrayOf(0x00000000, 0x8C000000.toInt(), 0xEA000000.toInt(), 0xFC000000.toInt()),
                cardBg = 0xF4000000.toInt(),
                laneStripBg = 0xF8000000.toInt(),
                subTextColor = 0xE6C8D4E2.toInt()
            )
        )
    )

    val NAMES: List<String> = ENTRIES.map { it.name }

    private fun migrateOldIndex(oldIdx: Int): Int = when (oldIdx) {
        1 -> 3    // 旧「暗夜黑金」-> 新索引 3
        2 -> 4    // 旧「实景卫星 3D」-> 新索引 4
        else -> 0 // 旧「通透昼夜」-> 新默认「冰川立体」
    }

    fun load(context: Context) {
        if (loaded) return
        val p = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ver = p.getInt(KEY_VER, 0)
        var d = p.getInt(KEY_DAY, 0)
        var n = p.getInt(KEY_NIGHT, 0)
        if (ver < PALETTE_VER) {
            d = migrateOldIndex(d)
            n = migrateOldIndex(n)
            p.edit().putInt(KEY_DAY, d).putInt(KEY_NIGHT, n).putInt(KEY_VER, PALETTE_VER).apply()
        }
        dayIndex = d.coerceIn(0, ENTRIES.lastIndex)
        nightIndex = n.coerceIn(0, ENTRIES.lastIndex)
        loaded = true
    }

    fun setDay(context: Context, idx: Int) {
        dayIndex = idx.coerceIn(0, ENTRIES.lastIndex)
        loaded = true
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putInt(KEY_DAY, dayIndex).putInt(KEY_VER, PALETTE_VER).apply()
        Wifi3DStreamHost.refreshTheme()
        GoogleWifi3DStreamHost.refreshTheme()
    }

    fun setNight(context: Context, idx: Int) {
        nightIndex = idx.coerceIn(0, ENTRIES.lastIndex)
        loaded = true
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putInt(KEY_NIGHT, nightIndex).putInt(KEY_VER, PALETTE_VER).apply()
        Wifi3DStreamHost.refreshTheme()
        GoogleWifi3DStreamHost.refreshTheme()
    }

    fun specFor(isNight: Boolean): ThemeSpec =
        if (isNight) ENTRIES[nightIndex.coerceIn(0, ENTRIES.lastIndex)].night
        else ENTRIES[dayIndex.coerceIn(0, ENTRIES.lastIndex)].day

    fun dayName(): String = ENTRIES[dayIndex.coerceIn(0, ENTRIES.lastIndex)].name
    fun nightName(): String = ENTRIES[nightIndex.coerceIn(0, ENTRIES.lastIndex)].name
}
