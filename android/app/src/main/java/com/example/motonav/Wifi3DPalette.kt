package com.example.motonav

import android.content.Context
import android.graphics.Color
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Paint

/**
 * v26: 7 selectable color schemes for the Wi-Fi 3D round-screen navigation minimap.
 * Day and Night can each choose a different scheme independently!
 * Note: AMap 5-state traffic route colors (green/yellow/red/dark-red/blue) remain consistent
 * across all schemes so route congestion always matches AMap on the phone.
 */
object Wifi3DPalette {
    data class ThemeSpec(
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
        // 0. 现状 · 高德标准冷调
        PaletteEntry(
            id = 0,
            name = "高德标准冷调（默认）",
            subtitle = "原版微冷色调",
            day = ThemeSpec(
                mapMatrix = floatArrayOf(
                    0.94f, 0.00f, 0.00f, 0f, -4f,
                    0.00f, 1.06f, 0.02f, 0f,  4f,
                    0.00f, 0.05f, 1.15f, 0f, 12f,
                    0.00f, 0.00f, 0.00f, 1f,  0f
                ),
                traveledColor = 0xFF8C9CA8.toInt(),
                routeOutlineColor = 0xCC0D202C.toInt(),
                routeWidthScale = 1.0f,
                carFill = 0xFF1982F5.toInt(),
                carStroke = Color.WHITE,
                accentCore = 0xFF7CFBFF.toInt(),
                accentGlow = 0x5054F2FF,
                badgeFill = 0xB8185066.toInt(),
                badgeStroke = 0xCC9EEBF8.toInt(),
                topScrimColors = intArrayOf(0xEB052834.toInt(), 0xB0093C4C.toInt(), 0x380D4F62, 0x000D4F62),
                botScrimColors = intArrayOf(0x00052A36, 0x7A052A36, 0xD8042430.toInt(), 0xF5021820.toInt()),
                cardBg = 0xEE0D2836.toInt(),
                laneStripBg = 0xEC06202C.toInt(),
                subTextColor = 0xDDE0F8FF.toInt()
            ),
            night = ThemeSpec(
                mapMatrix = floatArrayOf(
                    0.82f, 0.00f, 0.00f, 0f, -8f,
                    0.00f, 0.88f, 0.00f, 0f, -4f,
                    0.00f, 0.02f, 0.96f, 0f,  0f,
                    0.00f, 0.00f, 0.00f, 1f,  0f
                ),
                traveledColor = 0xFF4A5C68.toInt(),
                routeOutlineColor = 0xD808141E.toInt(),
                routeWidthScale = 1.0f,
                carFill = Color.WHITE,
                carStroke = 0xFF0A2430.toInt(),
                accentCore = 0xFF7CFBFF.toInt(),
                accentGlow = 0x5054F2FF,
                badgeFill = 0xCC0D232E.toInt(),
                badgeStroke = 0xAA6AB4C8.toInt(),
                topScrimColors = intArrayOf(0xF502080C.toInt(), 0xC804121A.toInt(), 0x4004141D, 0x0004141D),
                botScrimColors = intArrayOf(0x0002080C, 0x88020A10.toInt(), 0xE202090E.toInt(), 0xFA000407.toInt()),
                cardBg = 0xEE07161E.toInt(),
                laneStripBg = 0xF204121A.toInt(),
                subTextColor = 0xDDE0F8FF.toInt()
            )
        ),

        // 1. 昼夜通透 · Glass（与圆屏固件 Style 16 同源）
        PaletteEntry(
            id = 1,
            name = "昼夜通透 · Glass",
            subtitle = "白天冰蓝通透 / 夜间 OLED 纯黑",
            day = ThemeSpec(
                mapMatrix = floatArrayOf(
                    0.82f, 0.04f, 0.00f, 0f, -6f,
                    0.02f, 1.08f, 0.04f, 0f,  6f,
                    0.00f, 0.08f, 1.22f, 0f, 18f,
                    0.00f, 0.00f, 0.00f, 1f,  0f
                ),
                traveledColor = 0xFF9FB3BD.toInt(),
                routeOutlineColor = 0xCC083444.toInt(),
                routeWidthScale = 1.0f,
                carFill = 0xFF0A84FF.toInt(),
                carStroke = Color.WHITE,
                accentCore = 0xFF35E0F5.toInt(),
                accentGlow = 0x5520D4EC,
                badgeFill = 0xC40E3B4A.toInt(),
                badgeStroke = 0xCC7CE6F7.toInt(),
                topScrimColors = intArrayOf(0xE8042B38.toInt(), 0xA8084456.toInt(), 0x340C596E, 0x000C596E),
                botScrimColors = intArrayOf(0x00042B38, 0x72042B38, 0xD203222E.toInt(), 0xF002161E.toInt()),
                cardBg = 0xEE092B38.toInt(),
                laneStripBg = 0xF0051F2A.toInt(),
                subTextColor = 0xE6C8F6FF.toInt()
            ),
            night = ThemeSpec(
                // Crush dark navy background down to OLED pure black while keeping cyan road highlights
                mapMatrix = floatArrayOf(
                    1.05f, 0.00f, 0.00f, 0f, -34f,
                    0.00f, 1.25f, 0.05f, 0f, -26f,
                    0.00f, 0.08f, 1.38f, 0f, -22f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF353F44.toInt(),
                routeOutlineColor = 0xE6000000.toInt(),
                routeWidthScale = 1.0f,
                carFill = Color.WHITE,
                carStroke = 0xFF00C8E0.toInt(),
                accentCore = 0xFF35E0F5.toInt(),
                accentGlow = 0x5800D2EB,
                badgeFill = 0xDC080C0E.toInt(),
                badgeStroke = 0xB035C8DC.toInt(),
                topScrimColors = intArrayOf(0xFA000000.toInt(), 0xCC02080A.toInt(), 0x4202080A, 0x0002080A),
                botScrimColors = intArrayOf(0x00000000, 0x8A000406.toInt(), 0xE8000204.toInt(), 0xFC000000.toInt()),
                cardBg = 0xF204090C.toInt(),
                laneStripBg = 0xF5020608.toInt(),
                subTextColor = 0xDDBEF4FF.toInt()
            )
        ),

        // 2. 赛博霓虹 · Neon（呼应手机导航页粉/青霓虹）
        PaletteEntry(
            id = 2,
            name = "赛博霓虹 · Neon",
            subtitle = "呼应手机导航粉青霓虹风格",
            day = ThemeSpec(
                mapMatrix = floatArrayOf(
                    1.05f, 0.00f, 0.05f, 0f,  4f,
                    0.00f, 0.94f, 0.00f, 0f, -2f,
                    0.05f, 0.00f, 1.14f, 0f, 12f,
                    0.00f, 0.00f, 0.00f, 1f,  0f
                ),
                traveledColor = 0xFFA99CC0.toInt(),
                routeOutlineColor = 0xCC240C38.toInt(),
                routeWidthScale = 1.0f,
                carFill = 0xFFFF4FB4.toInt(),
                carStroke = Color.WHITE,
                accentCore = 0xFFFF4FB4.toInt(),
                accentGlow = 0x55FF4FB4,
                badgeFill = 0xC828103C.toInt(),
                badgeStroke = 0xCCFF78C8.toInt(),
                topScrimColors = intArrayOf(0xEB220B34.toInt(), 0xAE2D1044.toInt(), 0x38361452, 0x00361452),
                botScrimColors = intArrayOf(0x00220B34, 0x78220B34, 0xD81B082A.toInt(), 0xF412051E.toInt()),
                cardBg = 0xEE1D0B2C.toInt(),
                laneStripBg = 0xF0150720.toInt(),
                subTextColor = 0xE6F2D4FF.toInt()
            ),
            night = ThemeSpec(
                mapMatrix = floatArrayOf(
                    1.12f, 0.00f, 0.14f, 0f, -18f,
                    0.00f, 0.78f, 0.04f, 0f, -20f,
                    0.12f, 0.04f, 1.28f, 0f, -10f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF3D3350.toInt(),
                routeOutlineColor = 0xE00E0618.toInt(),
                routeWidthScale = 1.0f,
                carFill = Color.WHITE,
                carStroke = 0xFFFF4FB4.toInt(),
                accentCore = 0xFF00E5FF.toInt(),
                accentGlow = 0x5800E5FF,
                badgeFill = 0xD8160B22.toInt(),
                badgeStroke = 0xB8FF4FB4.toInt(),
                topScrimColors = intArrayOf(0xF60C0514.toInt(), 0xCC12081E.toInt(), 0x42140922, 0x00140922),
                botScrimColors = intArrayOf(0x000C0514, 0x880C0514.toInt(), 0xE4090410.toInt(), 0xFA06020A.toInt()),
                cardBg = 0xF012081C.toInt(),
                laneStripBg = 0xF40B0412.toInt(),
                subTextColor = 0xE6DFC2FF.toInt()
            )
        ),

        // 3. 碳纤黑金 · Carbon Gold
        PaletteEntry(
            id = 3,
            name = "碳纤黑金 · Carbon Gold",
            subtitle = "运动仪表风，碳黑配琥珀金",
            day = ThemeSpec(
                mapMatrix = floatArrayOf(
                    1.06f, 0.04f, 0.00f, 0f,   4f,
                    0.02f, 1.00f, 0.00f, 0f,   0f,
                    0.00f, 0.00f, 0.86f, 0f, -10f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFFA39C90.toInt(),
                routeOutlineColor = 0xCC1C1810.toInt(),
                routeWidthScale = 1.0f,
                carFill = 0xFF1A1A1A.toInt(),
                carStroke = 0xFFF2B705.toInt(),
                accentCore = 0xFFFFC233.toInt(),
                accentGlow = 0x55F2B705,
                badgeFill = 0xD4161410.toInt(),
                badgeStroke = 0xCCF2B705.toInt(),
                topScrimColors = intArrayOf(0xEB18150E.toInt(), 0xB0201C12.toInt(), 0x38242014, 0x00242014),
                botScrimColors = intArrayOf(0x0018150E, 0x7A18150E, 0xDA14110B.toInt(), 0xF40E0C08.toInt()),
                cardBg = 0xEE181510.toInt(),
                laneStripBg = 0xF0110F0B.toInt(),
                subTextColor = 0xE6FFE29E.toInt()
            ),
            night = ThemeSpec(
                // Desaturated dark carbon with warm golden highlights
                mapMatrix = floatArrayOf(
                    0.72f, 0.36f, 0.10f, 0f, -24f,
                    0.32f, 0.66f, 0.08f, 0f, -24f,
                    0.18f, 0.24f, 0.42f, 0f, -26f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF3A3833.toInt(),
                routeOutlineColor = 0xE6080808.toInt(),
                routeWidthScale = 1.0f,
                carFill = 0xFFF2B705.toInt(),
                carStroke = Color.BLACK,
                accentCore = 0xFFFFC233.toInt(),
                accentGlow = 0x58F2B705,
                badgeFill = 0xE0100F0C.toInt(),
                badgeStroke = 0xB8D9A520.toInt(),
                topScrimColors = intArrayOf(0xFA090806.toInt(), 0xCC0E0D0A.toInt(), 0x42100F0B, 0x00100F0B),
                botScrimColors = intArrayOf(0x00090806, 0x8A090806.toInt(), 0xE6070605.toInt(), 0xFC040403.toInt()),
                cardBg = 0xF20D0C09.toInt(),
                laneStripBg = 0xF5090806.toInt(),
                subTextColor = 0xE6E5CB88.toInt()
            )
        ),

        // 4. 暖调地图 · Apple 风
        PaletteEntry(
            id = 4,
            name = "暖调地图 · Apple 风",
            subtitle = "柔和暖米色，长时间看最舒适",
            day = ThemeSpec(
                mapMatrix = floatArrayOf(
                    1.06f, 0.02f, 0.00f, 0f,  6f,
                    0.02f, 1.03f, 0.00f, 0f,  3f,
                    0.00f, 0.00f, 0.90f, 0f, -6f,
                    0.00f, 0.00f, 0.00f, 1f,  0f
                ),
                traveledColor = 0xFFB6B0A5.toInt(),
                routeOutlineColor = 0xCC242220.toInt(),
                routeWidthScale = 1.0f,
                carFill = 0xFF0A84FF.toInt(),
                carStroke = Color.WHITE,
                accentCore = 0xFF64D2FF.toInt(),
                accentGlow = 0x500A84FF,
                badgeFill = 0xCC1E2024.toInt(),
                badgeStroke = 0xB8D4D8DF.toInt(),
                topScrimColors = intArrayOf(0xE61C1E22.toInt(), 0xA824262B.toInt(), 0x342A2C32, 0x002A2C32),
                botScrimColors = intArrayOf(0x001C1E22, 0x761C1E22, 0xD4181A1E.toInt(), 0xF0121417.toInt()),
                cardBg = 0xEE1C1E22.toInt(),
                laneStripBg = 0xF015171A.toInt(),
                subTextColor = 0xE6E2E5EC.toInt()
            ),
            night = ThemeSpec(
                // Neutral warm slate grey (removes AMap's cold blue cast)
                mapMatrix = floatArrayOf(
                    1.02f, 0.14f, 0.06f, 0f,  -4f,
                    0.08f, 0.98f, 0.06f, 0f,  -6f,
                    0.06f, 0.08f, 0.80f, 0f, -12f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF4C525C.toInt(),
                routeOutlineColor = 0xDC121418.toInt(),
                routeWidthScale = 1.0f,
                carFill = 0xFF0A84FF.toInt(),
                carStroke = Color.WHITE,
                accentCore = 0xFF64D2FF.toInt(),
                accentGlow = 0x5064D2FF,
                badgeFill = 0xD81C1C1E.toInt(),
                badgeStroke = 0xA88E8E93.toInt(),
                topScrimColors = intArrayOf(0xF2121316.toInt(), 0xC416181C.toInt(), 0x401A1C20, 0x001A1C20),
                botScrimColors = intArrayOf(0x00121316, 0x84121316.toInt(), 0xE0101114.toInt(), 0xF80A0B0D.toInt()),
                cardBg = 0xF018191C.toInt(),
                laneStripBg = 0xF4121316.toInt(),
                subTextColor = 0xE6D8DCE2.toInt()
            )
        ),

        // 5. 战术夜视 · Tactical
        PaletteEntry(
            id = 5,
            name = "战术夜视 · Tactical",
            subtitle = "夜骑护眼低眩光绿调",
            day = ThemeSpec(
                mapMatrix = floatArrayOf(
                    0.90f, 0.04f, 0.00f, 0f,  -4f,
                    0.02f, 1.06f, 0.02f, 0f,   2f,
                    0.00f, 0.02f, 0.84f, 0f, -10f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF9BA38E.toInt(),
                routeOutlineColor = 0xCC12200E.toInt(),
                routeWidthScale = 1.0f,
                carFill = 0xFF2E7D32.toInt(),
                carStroke = Color.WHITE,
                accentCore = 0xFF69F0AE.toInt(),
                accentGlow = 0x5043A047,
                badgeFill = 0xD0122010.toInt(),
                badgeStroke = 0xCC76D66E.toInt(),
                topScrimColors = intArrayOf(0xEB0E1A0C.toInt(), 0xB0142412.toInt(), 0x38182C16, 0x00182C16),
                botScrimColors = intArrayOf(0x000E1A0C, 0x7A0E1A0C, 0xD80A1408.toInt(), 0xF4060D05.toInt()),
                cardBg = 0xEE0D1A0C.toInt(),
                laneStripBg = 0xF0081208.toInt(),
                subTextColor = 0xE6C8FFC0.toInt()
            ),
            night = ThemeSpec(
                // Night-vision monochrome green on deep black (minimal blue glare!)
                mapMatrix = floatArrayOf(
                    0.18f, 0.14f, 0.04f, 0f, -20f,
                    0.22f, 0.96f, 0.24f, 0f, -22f,
                    0.06f, 0.14f, 0.18f, 0f, -22f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF1E3A21.toInt(),
                routeOutlineColor = 0xE6020802.toInt(),
                routeWidthScale = 1.0f,
                carFill = 0xFF7CFF6B.toInt(),
                carStroke = Color.BLACK,
                accentCore = 0xFF39FF14.toInt(),
                accentGlow = 0x5539FF14,
                badgeFill = 0xE2020A03.toInt(),
                badgeStroke = 0xB038C748.toInt(),
                topScrimColors = intArrayOf(0xFA010501.toInt(), 0xCC020902.toInt(), 0x42030C03, 0x00030C03),
                botScrimColors = intArrayOf(0x00010501, 0x8A010601.toInt(), 0xE8010401.toInt(), 0xFC000200.toInt()),
                cardBg = 0xF2020A03.toInt(),
                laneStripBg = 0xF5010602.toInt(),
                subTextColor = 0xE69CFF8A.toInt()
            )
        ),

        // 6. 强光高对比 · Sunlight
        PaletteEntry(
            id = 6,
            name = "强光高对比 · Sunlight",
            subtitle = "正午烈日高反差 + 加粗路线",
            day = ThemeSpec(
                // High contrast crisp bright map
                mapMatrix = floatArrayOf(
                    1.32f, 0.00f, 0.00f, 0f, -34f,
                    0.00f, 1.32f, 0.00f, 0f, -34f,
                    0.00f, 0.00f, 1.32f, 0f, -34f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF9EA4AA.toInt(),
                routeOutlineColor = 0xF0000000.toInt(),
                routeWidthScale = 1.28f,
                carFill = 0xFF0050FF.toInt(),
                carStroke = Color.WHITE,
                accentCore = 0xFF4DA3FF.toInt(),
                accentGlow = 0x600050FF,
                badgeFill = 0xE6000000.toInt(),
                badgeStroke = 0xE6FFFFFF.toInt(),
                topScrimColors = intArrayOf(0xF0000000.toInt(), 0xBA000000.toInt(), 0x3C000000, 0x00000000),
                botScrimColors = intArrayOf(0x00000000, 0x84000000.toInt(), 0xE0000000.toInt(), 0xF8000000.toInt()),
                cardBg = 0xF2000000.toInt(),
                laneStripBg = 0xF5000000.toInt(),
                subTextColor = 0xF2FFFFFF.toInt()
            ),
            night = ThemeSpec(
                // Pure monochrome high-contrast black + silver roads
                mapMatrix = floatArrayOf(
                    0.65f, 0.65f, 0.25f, 0f, -40f,
                    0.65f, 0.65f, 0.25f, 0f, -40f,
                    0.65f, 0.65f, 0.25f, 0f, -40f,
                    0.00f, 0.00f, 0.00f, 1f,   0f
                ),
                traveledColor = 0xFF44484D.toInt(),
                routeOutlineColor = 0xF0000000.toInt(),
                routeWidthScale = 1.28f,
                carFill = Color.WHITE,
                carStroke = 0xFF0050FF.toInt(),
                accentCore = 0xFF4DA3FF.toInt(),
                accentGlow = 0x604DA3FF,
                badgeFill = 0xEC000000.toInt(),
                badgeStroke = 0xD8D0D0D0.toInt(),
                topScrimColors = intArrayOf(0xFC000000.toInt(), 0xD0000000.toInt(), 0x48000000, 0x00000000),
                botScrimColors = intArrayOf(0x00000000, 0x90000000.toInt(), 0xEC000000.toInt(), 0xFC000000.toInt()),
                cardBg = 0xF5000000.toInt(),
                laneStripBg = 0xF8000000.toInt(),
                subTextColor = 0xF0E6E6E6.toInt()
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
