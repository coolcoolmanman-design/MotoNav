package com.example.motonav

import android.content.Context
import android.graphics.Color
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Paint
import com.amap.api.maps.AMap

/**
 * v27: 3 genuinely distinct, engine-level visual styles for the Wi-Fi 3D round-screen minimap
 * (Day and Night can each choose a different style independently):
 * 0. 通透昼夜（清爽矢量）: AMap NORMAL day / OLED-crushed NIGHT + ice-cyan glass HUD
 * 1. 暗夜黑金（运动仪表）: Forced AMap NIGHT all-day + OLED carbon black + amber-gold HUD/car/arc
 * 2. 实景卫星 3D（航拍实景）: AMap SATELLITE aerial imagery + high-contrast pure-black HUD + 1.22x bold route
 *
 * AMap 5-state traffic route colors (green/yellow/red/dark-red/blue) stay consistent across all 3 styles.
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

    @Volatile var dayIndex: Int = 0
        private set
    @Volatile var nightIndex: Int = 0
        private set
    @Volatile private var loaded = false

    val ENTRIES: List<PaletteEntry> = listOf(
        // 0. 通透昼夜（清爽矢量）
        PaletteEntry(
            id = 0,
            name = "通透昼夜（清爽矢量）",
            subtitle = "白天浅色通透 / 夜间 OLED 深蓝黑",
            day = ThemeSpec(
                mapType = AMap.MAP_TYPE_NORMAL,
                mapMatrix = floatArrayOf(
                    0.92f, 0.00f, 0.00f, 0f, -4f,
                    0.00f, 1.06f, 0.03f, 0f,  4f,
                    0.00f, 0.06f, 1.18f, 0f, 14f,
                    0.00f, 0.00f, 0.00f, 1f,  0f
                ),
                traveledColor = 0xFF8C9CA8.toInt(),
                routeOutlineColor = 0xCC0D202C.toInt(),
                routeWidthScale = 1.0f,
                carFill = 0xFF0A84FF.toInt(),
                carStroke = Color.WHITE,
                accentCore = 0xFF35E0F5.toInt(),
                accentGlow = 0x5520D4EC,
                badgeFill = 0xC80A2836.toInt(),
                badgeStroke = 0xCC86E6F7.toInt(),
                topScrimColors = intArrayOf(0xEB052834.toInt(), 0xB0093C4C.toInt(), 0x380D4F62, 0x000D4F62),
                botScrimColors = intArrayOf(0x00052A36, 0x7A052A36, 0xD8042430.toInt(), 0xF5021820.toInt()),
                cardBg = 0xEE0A2634.toInt(),
                laneStripBg = 0xF0051D28.toInt(),
                subTextColor = 0xE6C8F4FF.toInt()
            ),
            night = ThemeSpec(
                mapType = AMap.MAP_TYPE_NIGHT,
                mapMatrix = floatArrayOf(
                    1.02f, 0.00f, 0.00f, 0f, -30f,
                    0.00f, 1.20f, 0.04f, 0f, -24f,
                    0.00f, 0.06f, 1.32f, 0f, -18f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF3A4A54.toInt(),
                routeOutlineColor = 0xE6000000.toInt(),
                routeWidthScale = 1.0f,
                carFill = Color.WHITE,
                carStroke = 0xFF00C8E0.toInt(),
                accentCore = 0xFF35E0F5.toInt(),
                accentGlow = 0x5800D2EB,
                badgeFill = 0xDC060E12.toInt(),
                badgeStroke = 0xB84AC8DC.toInt(),
                topScrimColors = intArrayOf(0xFA000000.toInt(), 0xCC02080A.toInt(), 0x4202080A, 0x0002080A),
                botScrimColors = intArrayOf(0x00000000, 0x8A000406.toInt(), 0xE8000204.toInt(), 0xFC000000.toInt()),
                cardBg = 0xF2040A0E.toInt(),
                laneStripBg = 0xF5020608.toInt(),
                subTextColor = 0xDDBEF4FF.toInt()
            )
        ),

        // 1. 暗夜黑金（全天深色运动仪表）
        PaletteEntry(
            id = 1,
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

        // 2. 实景卫星 3D（高德航拍实景）
        PaletteEntry(
            id = 2,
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
                // Darken satellite imagery for comfortable night riding while preserving real landmarks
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

    fun load(context: Context) {
        if (loaded) return
        val p = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        dayIndex = p.getInt(KEY_DAY, 0).coerceIn(0, ENTRIES.lastIndex)
        nightIndex = p.getInt(KEY_NIGHT, 0).coerceIn(0, ENTRIES.lastIndex)
        loaded = true
    }

    fun setDay(context: Context, idx: Int) {
        dayIndex = idx.coerceIn(0, ENTRIES.lastIndex)
        loaded = true
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putInt(KEY_DAY, dayIndex).apply()
        Wifi3DStreamHost.refreshTheme()
    }

    fun setNight(context: Context, idx: Int) {
        nightIndex = idx.coerceIn(0, ENTRIES.lastIndex)
        loaded = true
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putInt(KEY_NIGHT, nightIndex).apply()
        Wifi3DStreamHost.refreshTheme()
    }

    fun specFor(isNight: Boolean): ThemeSpec =
        if (isNight) ENTRIES[nightIndex.coerceIn(0, ENTRIES.lastIndex)].night
        else ENTRIES[dayIndex.coerceIn(0, ENTRIES.lastIndex)].day

    fun dayName(): String = ENTRIES[dayIndex.coerceIn(0, ENTRIES.lastIndex)].name
    fun nightName(): String = ENTRIES[nightIndex.coerceIn(0, ENTRIES.lastIndex)].name
}
