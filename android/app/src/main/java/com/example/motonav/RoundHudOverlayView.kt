package com.example.motonav

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.view.View
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin

/**
 * 466x466 circular HUD overlay matching the Day ("日光通透") / Night ("暗夜纯黑") marketing design:
 * - Day/Night adaptive gradient scrims & glass badges
 * - Top clock + condensed bold turn distance + rounded turn arrow
 * - Center lane guidance bar (recommended lanes = dark rounded tiles + bold white arrow;
 *   non-recommended = thin light-grey arrow with no tile)
 * - Left glass speed badge + Bottom-Left compass N badge
 * - Right single-light glowing ring OR multi-light frosted vertical card (Left/Straight/Right)
 *   + Red-ring speed limit badge with automatic non-overlapping positioning
 * - On-route mini traffic light indicator when approaching signalized intersection
 * - Junction enlargement floating card (AMapNaviCross):
 *   - Top arrow & distance shrink adaptively above the card with zero overlap
 *   - Lane guidance bar shrinks and integrates into a dark translucent strip at the bottom of the card
 * - Outer glowing cyan progress arc + red tip dot + pure black circular outer mask
 */
class RoundHudOverlayView(context: Context) : View(context) {
    data class HudState(
        val dir: String = "S",
        val distM: Int = 0,
        val speedKmh: Int = 0,
        val camLimit: Int = 0,
        val camDistM: Int = 0,
        val lightDistM: Int = -1,
        val lightColor: Int = 0,          // 1=red, 2=green, 3=yellow (single light)
        val lightSec: Int = 0,            // live countdown seconds
        val multiLights: List<AmapAutoTrafficReceiver.DirLight> = emptyList(),
        val lanes: IntArray = IntArray(0),
        val roadName: String = "",
        val remainM: Int = 0,
        val remainS: Int = 0,
        val bearingDeg: Float = 0f,
        val tripProgress: Float = 0.25f,
        val isNight: Boolean = false,
        // v19: full cockpit telemetry
        val trafficSegs: List<Wifi3DStreamHost.TrafficSeg> = emptyList(),
        val routeTotalM: Int = 0,
        val nextDir: String = "",
        val rerouting: Boolean = false,
        val gpsWeak: Boolean = false,
        val fasterMin: Int = 0,
        val alertLabel: String = "",
        val alertDistM: Int = 0,
        val alertSeverity: Int = 1,       // 1=amber, 2=red
        val tpmsAlert: String = "",
        val callerName: String = ""
    )

    private var state = HudState()
    private var crossBitmap: Bitmap? = null
    private var modeCrossActive: Boolean = false
    private var arrivalSummary: Wifi3DStreamHost.ArrivalSummary? = null

    private val side = 466f
    private val cx = side / 2f
    private val cy = side / 2f
    private val timeFmt = SimpleDateFormat("HH:mm", Locale.getDefault())

    private var cachedScrimSpec: Wifi3DPalette.ThemeSpec? = null
    private val topScrimPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val botScrimPaint = Paint(Paint.ANTI_ALIAS_FLAG)

    private fun ensureScrims(spec: Wifi3DPalette.ThemeSpec) {
        if (cachedScrimSpec === spec) return
        cachedScrimSpec = spec
        topScrimPaint.shader = LinearGradient(
            0f, 0f, 0f, 178f,
            spec.topScrimColors,
            floatArrayOf(0f, 0.38f, 0.73f, 1f), Shader.TileMode.CLAMP
        )
        botScrimPaint.shader = LinearGradient(
            0f, 305f, 0f, side,
            spec.botScrimColors,
            floatArrayOf(0f, 0.35f, 0.70f, 1f), Shader.TileMode.CLAMP
        )
    }

    private val arcBgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE; strokeWidth = 5f; strokeCap = Paint.Cap.ROUND; color = 0x75122630
    }
    private val arcGlowPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE; strokeWidth = 12f; strokeCap = Paint.Cap.ROUND; color = 0x5554F2FF
    }
    private val arcPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE; strokeWidth = 4.5f; strokeCap = Paint.Cap.ROUND; color = 0xFF7CFBFF.toInt()
    }
    private val dotPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL; color = 0xFFFF3B30.toInt()
    }

    private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
        setShadowLayer(7f, 1.5f, 3f, 0xDD00121A.toInt())
    }
    private val strokeTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = 0xEE031A22.toInt()
        style = Paint.Style.STROKE; strokeWidth = 6.5f; strokeJoin = Paint.Join.ROUND
        typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
    }

    private val badgeFill = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val badgeStroke = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 2.2f }

    private val maskPath = Path().apply {
        addRect(0f, 0f, side, side, Path.Direction.CW)
        addCircle(cx, cy, cx - 1f, Path.Direction.CCW)
        fillType = Path.FillType.EVEN_ODD
    }
    private val maskPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.BLACK; style = Paint.Style.FILL }

    private val outerArcRect = RectF(8.5f, 8.5f, side - 8.5f, side - 8.5f)
    private val innerArcRect = RectF(20f, 20f, side - 20f, side - 20f)
    private val overArcRect = RectF(3.5f, 3.5f, side - 3.5f, side - 3.5f)
    private val pillRect = RectF(cx - 98f, 388f, cx + 98f, 422f)
    // Junction enlargement image area (y=88..248); optional lane strip appends at y=248..280 without covering image pixels
    private val crossImgRect = RectF(74f, 88f, 392f, 248f)

    fun update(newState: HudState) {
        state = newState
        invalidate()
    }

    fun setCrossImage(bmp: Bitmap?) {
        crossBitmap = bmp
        if (bmp == null) modeCrossActive = false
        invalidate()
    }

    fun setModeCrossActive(active: Boolean) {
        modeCrossActive = active
        if (active) crossBitmap = null
        invalidate()
    }

    fun setArrivalSummary(summary: Wifi3DStreamHost.ArrivalSummary?) {
        arrivalSummary = summary
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val night = state.isNight
        val spec = Wifi3DPalette.specFor(night)
        ensureScrims(spec)
        val cross = crossBitmap
        val hasCross = (cross != null || modeCrossActive)
        badgeFill.color = spec.badgeFill
        badgeStroke.color = spec.badgeStroke

        // 1. Top & bottom scrims (stop top scrim above crossImgRect when junction card is visible)
        canvas.drawRect(0f, 0f, side, if (hasCross) 88f else 178f, topScrimPaint)
        canvas.drawRect(0f, 305f, side, side, botScrimPaint)

        // 2. On-route traffic light icon (when approaching a signal within 300m)
        if (!hasCross && state.lightDistM in 1..300) {
            val ly = (296f - (state.lightDistM / 300f) * 85f).coerceIn(208f, 286f)
            drawRouteTrafficLight(canvas, cx, ly)
        }

        // 3. Car chevron cursor pinned at (233, 326) using active palette colors
        //    v32: ALWAYS keep car cursor visible on the 3D route even when junction enlargement is active!
        val carY = if (hasCross && state.lanes.size >= 2) 330f else 326f
        drawCarCursor(canvas, cx, carY, spec)

        // 4. Dual concentric arcs:
        //    - Outer ring: AMap 5-state glass traffic bar (full-trip overview)
        //    - Inner ring: Restored next-junction distance countdown arc (500m -> 0m)
        val over = state.camLimit > 0 && state.speedKmh > state.camLimit
        drawDualConcentricArcs(
            canvas = canvas,
            tripProgress = state.tripProgress,
            segs = state.trafficSegs,
            routeTotalM = state.routeTotalM,
            dir = state.dir,
            distM = state.distM,
            lightDistM = state.lightDistM,
            night = night,
            over = over
        )

        // 5. Header + Junction Enlargement Card (full unoccluded image + separate bottom lane strip)
        val (numStr, unitStr) = formatDist(state.distM)
        if (hasCross) {
            // Compact top clock (or incoming call pill)
            if (state.callerName.isNotEmpty()) {
                drawIncomingCallPill(canvas, state.callerName)
            } else {
                textPaint.textScaleX = 1f
                textPaint.textSize = 15f
                textPaint.textAlign = Paint.Align.CENTER
                textPaint.color = 0xE6FFFFFF.toInt()
                canvas.drawText(timeFmt.format(Date()), cx, 32f, textPaint)
            }

            // Adaptive compact turn arrow + distance centered horizontally, strictly above y=88
            textPaint.color = Color.WHITE
            textPaint.textAlign = Paint.Align.LEFT
            textPaint.textScaleX = 0.84f
            textPaint.textSize = 36f
            val nw = textPaint.measureText(numStr)
            textPaint.textScaleX = 1f
            textPaint.textSize = 16f
            val uw = textPaint.measureText(unitStr)
            val arrowW = 28f
            val totalW = arrowW + 10f + nw + 4f + uw
            val startX = cx - totalW / 2f

            drawTurnArrow(canvas, state.dir, startX + arrowW / 2f, 62f, 0.43f)
            textPaint.textScaleX = 0.84f
            textPaint.textSize = 36f
            canvas.drawText(numStr, startX + arrowW + 10f, 76f, textPaint)
            textPaint.textScaleX = 1f
            textPaint.textSize = 16f
            canvas.drawText(unitStr, startX + arrowW + 10f + nw + 4f, 75f, textPaint)

            val hasLanes = state.lanes.size >= 2
            val cardRect = RectF(
                crossImgRect.left,
                crossImgRect.top,
                crossImgRect.right,
                if (hasLanes) crossImgRect.bottom + 32f else crossImgRect.bottom
            )
            val cardClip = Path().apply { addRoundRect(cardRect, 16f, 16f, Path.Direction.CW) }
            canvas.save()
            canvas.clipPath(cardClip)
            canvas.drawColor(spec.cardBg)
            if (cross != null && !cross.isRecycled) {
                canvas.drawBitmap(
                    cross,
                    Rect(0, 0, cross.width, cross.height),
                    crossImgRect,
                    Paint(Paint.FILTER_BITMAP_FLAG)
                )
            }
            if (hasLanes) {
                val stripTop = crossImgRect.bottom
                canvas.drawRect(
                    cardRect.left, stripTop, cardRect.right, cardRect.bottom,
                    Paint(Paint.ANTI_ALIAS_FLAG).apply { color = spec.laneStripBg }
                )
                canvas.drawLine(
                    cardRect.left, stripTop, cardRect.right, stripTop,
                    Paint(Paint.ANTI_ALIAS_FLAG).apply { color = (spec.accentCore and 0x00FFFFFF) or 0x66000000; strokeWidth = 1.2f }
                )
                drawLaneBar(canvas, state.lanes, cx, stripTop + 3f, night, scale = 0.68f)
            }
            canvas.restore()
            val borderP = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE; strokeWidth = 2.5f; color = (spec.accentCore and 0x00FFFFFF) or 0xCC000000.toInt()
            }
            canvas.drawRoundRect(cardRect, 16f, 16f, borderP)
        } else {
            // Normal top clock (or incoming call floating emerald pill!)
            if (state.callerName.isNotEmpty()) {
                drawIncomingCallPill(canvas, state.callerName)
            } else {
                textPaint.textScaleX = 1f
                textPaint.textSize = 19f
                textPaint.textAlign = Paint.Align.CENTER
                textPaint.color = Color.WHITE
                canvas.drawText(timeFmt.format(Date()), cx, 44f, textPaint)
            }

            // Big rounded turn arrow + condensed tall distance (matches marketing image!)
            drawTurnArrow(canvas, state.dir, 146f, 114f, 1.0f)
            // Consecutive turn "next turn" mini pill tucked cleanly to the left of main arrow
            if (state.nextDir.isNotEmpty() && state.nextDir != "S") {
                drawNextTurnPill(canvas, state.nextDir, 84f, 118f, night)
            }
            textPaint.textScaleX = 0.78f
            textPaint.textSize = 92f
            textPaint.textAlign = Paint.Align.LEFT
            val numW = textPaint.measureText(numStr)
            canvas.drawText(numStr, 198f, 148f, textPaint)
            textPaint.textScaleX = 1f
            textPaint.textSize = 27f
            canvas.drawText(unitStr, 202f + numW, 146f, textPaint)

            // Lane guidance bar directly below distance (y = 164..202)
            if (state.lanes.size >= 2) {
                drawLaneBar(canvas, state.lanes, cx, 164f, night, scale = 1.0f)
            }

            // Priority status/safety alert pill (y = 208..236, single slot -> zero overlap!)
            val statusPill = resolvePriorityPill(state)
            if (statusPill != null) {
                drawStatusPill(canvas, statusPill.first, statusPill.second, cx, 222f)
            }
        }

        // 6. Left side: glass speed badge (red glowing border when overspeeding!) + bottom-left compass N
        val sx = if (hasCross) 74f else 68f
        val sy = if (hasCross) 312f else 242f
        val sr = if (hasCross) 27f else 33f
        if (over) {
            canvas.drawCircle(sx, sy, sr + 4f, Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE; strokeWidth = 5f; color = 0x88FF3B30.toInt()
            })
            canvas.drawCircle(sx, sy, sr, Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.FILL; color = 0xD83A0B0B.toInt()
            })
            canvas.drawCircle(sx, sy, sr, Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE; strokeWidth = 2.8f; color = 0xFFFF3B30.toInt()
            })
        } else {
            canvas.drawCircle(sx, sy, sr, badgeFill)
            canvas.drawCircle(sx, sy, sr, badgeStroke)
        }
        textPaint.textScaleX = 0.90f
        textPaint.textAlign = Paint.Align.CENTER
        textPaint.textSize = if (hasCross) 25f else 29f
        textPaint.color = if (over) 0xFFFF3B30.toInt() else Color.WHITE
        canvas.drawText(state.speedKmh.coerceAtLeast(0).toString(), sx, sy + (if (hasCross) 4f else 5f), textPaint)
        textPaint.textScaleX = 1f
        textPaint.textSize = if (hasCross) 10.5f else 12.5f
        textPaint.color = spec.subTextColor
        canvas.drawText("km/h", sx, sy + (if (hasCross) 16f else 20f), textPaint)
        textPaint.color = Color.WHITE

        if (!hasCross) {
            drawCompassBadge(canvas, 84f, 326f, -state.bearingDeg, night)
        }

        // 7. Right side (and top-layered below-right when junction enlargement is visible!):
        //    Traffic light countdowns are ALWAYS drawn on top, NEVER occluded by crossImgRect!
        val multi = state.multiLights
        val hasMulti = multi.any { it.color in 1..3 && it.seconds > 0 }
        val hasSingle = state.lightSec > 0 && state.lightColor in 1..3
        if (!hasCross) {
            if (hasMulti || hasSingle) {
                val displayLights = if (hasMulti) multi else {
                    val slot = when (state.dir) {
                        "L", "SL", "U" -> AmapAutoTrafficReceiver.DIR_LEFT
                        "R", "SR" -> AmapAutoTrafficReceiver.DIR_RIGHT
                        else -> AmapAutoTrafficReceiver.DIR_STRAIGHT
                    }
                    listOf(AmapAutoTrafficReceiver.DirLight(slot, state.lightColor, state.lightSec))
                }
                drawVerticalProposalAMultiLight(canvas, displayLights, state.dir, spec, compact = false)
                if (state.camLimit > 0) {
                    drawSpeedLimitBadge(canvas, 382f, 330f, state.camLimit, radius = 21f)
                }
            } else {
                if (state.lightDistM in 1..300) {
                    drawRightAlertBadge(canvas, 396f, 240f, "${state.lightDistM}m", 0xFFE53935.toInt(), night)
                } else if (state.camDistM in 1..800 && state.camLimit > 0) {
                    drawRightAlertBadge(canvas, 396f, 240f, "${state.camDistM}m", 0xFFFF9500.toInt(), night)
                }
                if (state.camLimit > 0) {
                    drawSpeedLimitBadge(canvas, 380f, 314f, state.camLimit, radius = 23f)
                }
            }
        } else {
            // Junction enlargement active: place speed limit next to speed badge on left if traffic light is shown,
            // and render compact Proposal A vertical capsule cleanly below-right of cardRect!
            if (hasMulti || hasSingle) {
                if (state.camLimit > 0) {
                    drawSpeedLimitBadge(canvas, 130f, 312f, state.camLimit, radius = 20f)
                }
                val displayLights = if (hasMulti) multi else {
                    val slot = when (state.dir) {
                        "L", "SL", "U" -> AmapAutoTrafficReceiver.DIR_LEFT
                        "R", "SR" -> AmapAutoTrafficReceiver.DIR_RIGHT
                        else -> AmapAutoTrafficReceiver.DIR_STRAIGHT
                    }
                    listOf(AmapAutoTrafficReceiver.DirLight(slot, state.lightColor, state.lightSec))
                }
                drawVerticalProposalAMultiLight(canvas, displayLights, state.dir, spec, compact = true)
            } else if (state.camLimit > 0) {
                drawSpeedLimitBadge(canvas, 388f, 312f, state.camLimit, radius = 22f)
            }
        }

        // 8. TPMS abnormal alert pill (only visible on low pressure / high temp!) + Bottom road name
        if (state.tpmsAlert.isNotEmpty() && arrivalSummary == null) {
            drawStatusPill(canvas, "⚠ ${state.tpmsAlert}", 0xFFD93025.toInt(), cx, 336f)
        }
        val road = state.roadName.ifBlank { "按路线行驶" }
        textPaint.textScaleX = 1f
        strokeTextPaint.textSize = 27f
        strokeTextPaint.textAlign = Paint.Align.CENTER
        textPaint.textSize = 27f
        textPaint.textAlign = Paint.Align.CENTER
        canvas.drawText(road, cx, 372f, strokeTextPaint)
        canvas.drawText(road, cx, 372f, textPaint)

        // 9. Bottom ETA + remaining distance pill
        canvas.drawRoundRect(pillRect, 17f, 17f, badgeFill)
        canvas.drawRoundRect(pillRect, 17f, 17f, badgeStroke)
        val mins = ((state.remainS + 30) / 60).coerceAtLeast(1)
        val remKm = String.format(Locale.US, "%.1f km", state.remainM / 1000.0)
        textPaint.textSize = 20f
        canvas.drawText("${mins}分 · $remKm", cx, 412f, textPaint)

        // 9.5 Arrival destination celebration card (3.5s showcase before BLE handoff)
        arrivalSummary?.let { drawArrivalCard(canvas, it, night) }

        // 10. Pure black circular outer mask
        canvas.drawPath(maskPath, maskPaint)
    }

    /**
     * v20 同心双层圆弧：
     * 1) 外圈（r≈224.5）：全程行程总览高德玻璃光柱（已走灰 + 未知蓝 / 畅通绿 / 缓行黄 / 拥堵红 / 严重深红 + 玻璃高光 + 小车白点）
     * 2) 内圈（r≈213.0）：恢复原本的「路口距离倒计时弧」（500m → 0m 平滑推进，100m 内转为琥珀橙警示）
     */
    private fun drawDualConcentricArcs(
        canvas: Canvas,
        tripProgress: Float,
        segs: List<Wifi3DStreamHost.TrafficSeg>,
        routeTotalM: Int,
        dir: String,
        distM: Int,
        lightDistM: Int,
        night: Boolean,
        over: Boolean
    ) {
        val startDeg = 135f
        val totalSweep = 270f
        val frac = tripProgress.coerceIn(0.02f, 1f)
        val doneSweep = totalSweep * frac

        // ---- A. 外圈：高德路况玻璃光柱总览 ----
        val outerTrackP = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 6.2f; strokeCap = Paint.Cap.ROUND
            color = if (night) 0x8816242E.toInt() else 0x881E3440.toInt()
        }
        canvas.drawArc(outerArcRect, startDeg, totalSweep, false, outerTrackP)

        val segTotalM = (segs.maxOfOrNull { it.endM } ?: 0).coerceAtLeast(routeTotalM)
        if (segTotalM > 50 && segs.isNotEmpty()) {
            val segP = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE; strokeWidth = 6f; strokeCap = Paint.Cap.BUTT
            }
            // 默认剩余畅通绿底，防止路段极小缝隙露底
            val baseGreenP = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE; strokeWidth = 6f; strokeCap = Paint.Cap.ROUND
                color = 0xFF00D66C.toInt()
            }
            if (totalSweep - doneSweep > 0.8f) {
                canvas.drawArc(outerArcRect, startDeg + doneSweep, totalSweep - doneSweep, false, baseGreenP)
            }
            val totalF = segTotalM.toFloat()
            for (s in segs) {
                val f0 = (s.startM / totalF).coerceIn(frac, 1f)
                val f1 = (s.endM / totalF).coerceIn(frac, 1f)
                if (f1 - f0 < 0.002f) continue
                segP.color = when (s.status) {
                    4 -> 0xFF9E0B1C.toInt()   // 严重拥堵：猪肝深红
                    3 -> 0xFFFF3333.toInt()   // 拥堵：高德鲜红
                    2 -> 0xFFFFC400.toInt()   // 缓行：高德明黄
                    0 -> 0xFF2B8EFF.toInt()   // 未知路况：高德蓝
                    else -> 0xFF00D66C.toInt() // 畅通：高德亮绿
                }
                canvas.drawArc(outerArcRect, startDeg + f0 * totalSweep, (f1 - f0) * totalSweep, false, segP)
            }
        } else {
            val remGreenP = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE; strokeWidth = 6f; strokeCap = Paint.Cap.ROUND
                color = 0xFF00D66C.toInt()
            }
            if (totalSweep - doneSweep > 0.8f) {
                canvas.drawArc(outerArcRect, startDeg + doneSweep, totalSweep - doneSweep, false, remGreenP)
            }
        }
        // 已行驶部分：高德玻璃柱暗灰
        val traveledP = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 6.2f; strokeCap = Paint.Cap.ROUND
            color = if (night) 0xCC37474F.toInt() else 0xD0546E7A.toInt()
        }
        canvas.drawArc(outerArcRect, startDeg, doneSweep, false, traveledP)
        // 玻璃柱高光细边（还原高德玻璃质感）
        val glassSheenP = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 1.3f; strokeCap = Paint.Cap.ROUND
            color = 0x44FFFFFF
        }
        canvas.drawArc(outerArcRect, startDeg, totalSweep, false, glassSheenP)

        // 外圈行程当前位置小白点（带深色描边，与高德光柱小车游标一致）
        val tripRad = Math.toRadians((startDeg + doneSweep).toDouble())
        val rOuter = outerArcRect.width() / 2f
        val tx = cx + (rOuter * cos(tripRad)).toFloat()
        val ty = cy + (rOuter * sin(tripRad)).toFloat()
        canvas.drawCircle(tx, ty, 5.4f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xEE04121A.toInt() })
        canvas.drawCircle(tx, ty, 3.6f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE })

        // ---- B. 内圈：恢复原本的「路口距离倒计时弧」（500m → 0m） ----
        val innerTrackP = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 3.8f; strokeCap = Paint.Cap.ROUND
            color = if (night) 0x58102430 else 0x66122E3C
        }
        canvas.drawArc(innerArcRect, startDeg, totalSweep, false, innerTrackP)

        val stageFarM = 500
        val stageNearM = 100
        val effectiveDist = when {
            dir != "S" && distM >= 0 -> distM
            lightDistM in 0..300 -> lightDistM
            else -> distM
        }
        val inTurnZone = (dir != "S" && effectiveDist in 0..stageFarM) || (dir == "S" && lightDistM in 1..300)
        val turnFrac = if (inTurnZone) {
            ((stageFarM - effectiveDist.coerceIn(0, stageFarM)).toFloat() / stageFarM.toFloat()).coerceIn(0.03f, 1f)
        } else {
            0.03f
        }
        val spec = Wifi3DPalette.specFor(night)
        val isNearTurn = dir != "S" && effectiveDist in 0..stageNearM
        val innerGlowCol = if (isNearTurn) 0x66FF9F0A else spec.accentGlow
        val innerCoreCol = if (isNearTurn) 0xFFFFB340.toInt() else spec.accentCore
        val innerSweep = totalSweep * turnFrac

        if (inTurnZone) {
            canvas.drawArc(innerArcRect, startDeg, innerSweep, false, Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE; strokeWidth = 9.5f; strokeCap = Paint.Cap.ROUND; color = innerGlowCol
            })
        }
        canvas.drawArc(innerArcRect, startDeg, innerSweep, false, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 4.2f; strokeCap = Paint.Cap.ROUND; color = innerCoreCol
        })
        if (inTurnZone) {
            val turnRad = Math.toRadians((startDeg + innerSweep).toDouble())
            val rInner = innerArcRect.width() / 2f
            canvas.drawCircle(
                cx + (rInner * cos(turnRad)).toFloat(),
                cy + (rInner * sin(turnRad)).toFloat(),
                4.6f,
                Paint(Paint.ANTI_ALIAS_FLAG).apply { color = if (isNearTurn) 0xFFFF3B30.toInt() else 0xFFFFFFFF.toInt() }
            )
        }

        // ---- C. 超速外缘红光警示环（不覆盖路况光柱和路口距离弧） ----
        if (over) {
            canvas.drawArc(overArcRect, startDeg, totalSweep, false, Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE; strokeWidth = 9f; strokeCap = Paint.Cap.ROUND; color = 0x77FF3B30
            })
            canvas.drawArc(overArcRect, startDeg, totalSweep, false, Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE; strokeWidth = 3.2f; strokeCap = Paint.Cap.ROUND; color = 0xFFFF3B30.toInt()
            })
        }
    }

    private fun resolvePriorityPill(s: HudState): Pair<String, Int>? = when {
        s.rerouting -> "偏航 · 正在重新规划…" to 0xFFD97706.toInt()
        s.gpsWeak -> "GPS 信号弱" to 0xFFC2410C.toInt()
        s.fasterMin > 0 -> "发现更快路线 · 省${s.fasterMin}分钟" to 0xFF0F766E.toInt()
        s.alertLabel.isNotEmpty() -> {
            val d = if (s.alertDistM > 0) " ${s.alertDistM}m" else ""
            val bg = if (s.alertSeverity >= 2) 0xFFC62828.toInt() else 0xFFD97706.toInt()
            "${s.alertLabel}$d" to bg
        }
        else -> null
    }

    private fun drawStatusPill(canvas: Canvas, text: String, bgColor: Int, centerX: Float, centerY: Float) {
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE; textSize = 16f; textAlign = Paint.Align.CENTER
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
        }
        val tw = p.measureText(text)
        val halfW = (tw / 2f + 14f).coerceIn(58f, 150f)
        val rect = RectF(centerX - halfW, centerY - 14f, centerX + halfW, centerY + 14f)
        canvas.drawRoundRect(rect, 14f, 14f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = (bgColor and 0x00FFFFFF) or 0xDE000000.toInt() })
        canvas.drawRoundRect(rect, 14f, 14f, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 1.6f; color = 0x99FFFFFF.toInt()
        })
        canvas.drawText(text, centerX, centerY + 6f, p)
    }

    private fun drawNextTurnPill(canvas: Canvas, nextDir: String, centerX: Float, centerY: Float, night: Boolean) {
        val rect = RectF(centerX - 24f, centerY - 26f, centerX + 24f, centerY + 26f)
        canvas.drawRoundRect(rect, 12f, 12f, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (night) 0xCC0D232E.toInt() else 0xCC12394A.toInt()
        })
        canvas.drawRoundRect(rect, 12f, 12f, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 1.5f; color = 0x997CFBFF.toInt()
        })
        val lbl = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xCCBCEEFF.toInt(); textSize = 11f; textAlign = Paint.Align.CENTER; typeface = Typeface.DEFAULT_BOLD
        }
        canvas.drawText("随后", centerX, centerY - 12f, lbl)
        drawTurnArrow(canvas, nextDir, centerX, centerY + 9f, 0.36f)
    }

    private fun drawIncomingCallPill(canvas: Canvas, caller: String) {
        val label = "📞 ${caller.take(12)}"
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE; textSize = 17f; textAlign = Paint.Align.CENTER
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
        }
        val halfW = (p.measureText(label) / 2f + 16f).coerceIn(72f, 146f)
        val rect = RectF(cx - halfW, 20f, cx + halfW, 52f)
        canvas.drawRoundRect(rect, 16f, 16f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xE615803D.toInt() })
        canvas.drawRoundRect(rect, 16f, 16f, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 2f; color = 0xFF86EFAC.toInt()
        })
        canvas.drawText(label, cx, 42f, p)
    }

    private fun drawArrivalCard(canvas: Canvas, s: Wifi3DStreamHost.ArrivalSummary, night: Boolean) {
        canvas.drawRect(0f, 0f, side, side, Paint().apply { color = 0x99000000.toInt() })
        val rect = RectF(74f, 128f, 392f, 338f)
        canvas.drawRoundRect(rect, 26f, 26f, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (night) 0xEE0B1F2A.toInt() else 0xEE103444.toInt()
        })
        canvas.drawRoundRect(rect, 26f, 26f, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 2.6f; color = 0xFF30D158.toInt()
        })
        val titleP = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xFF4ADE80.toInt(); textSize = 28f; textAlign = Paint.Align.CENTER
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
        }
        canvas.drawText("✓ 已到达目的地", cx, 178f, titleP)
        val km = String.format(Locale.US, "%.1f", s.meters / 1000.0)
        val valP = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE; textSize = 30f; textAlign = Paint.Align.CENTER
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
        }
        val subP = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xBBCCEEF8.toInt(); textSize = 14f; textAlign = Paint.Align.CENTER
        }
        val cols = listOf(Triple(km, "公里", 132f), Triple("${s.minutes.coerceAtLeast(1)}", "分钟", cx), Triple("${s.maxKmh}", "最高km/h", 334f))
        for ((v, u, x) in cols) {
            canvas.drawText(v, x, 256f, valP)
            canvas.drawText(u, x, 282f, subP)
        }
        canvas.drawText("即将切回圆屏待机…", cx, 320f, subP)
    }

    private fun lightColorInt(c: Int): Int = when (c) {
        1 -> 0xFFFF453A.toInt()   // Red
        2 -> 0xFF30D158.toInt()   // Green
        3 -> 0xFFFFD60A.toInt()   // Yellow
        else -> 0xFF6E7F8A.toInt() // Muted grey
    }

    /**
     * v32 方案 A 精修版「右侧贴边竖排子胶囊 + 实心车规级矢量方向图标」：
     * - 只渲染实际有效的 1~3 个方向（彻底告别死灰空占位圆）
     * - 单相位智能去冗余：当多个方向同色且倒计时差 ≤ 1s（如圆盘满屏灯同时报「左:绿28s 直:绿27s」）时，
     *   自动合并为当前导航转向单灯；多相位差异灯（如「左:红144s 直:红61s」）完整保留
     * - 每行子胶囊为「左实心粗体方向图标 + 右饱满发光色圆大读秒」，当前行驶方向微亮强调
     */
    private fun drawVerticalProposalAMultiLight(
        canvas: Canvas,
        lights: List<AmapAutoTrafficReceiver.DirLight>,
        navDir: String,
        spec: Wifi3DPalette.ThemeSpec,
        compact: Boolean
    ) {
        val rawActive = lights.filter { it.color in 1..3 && it.seconds > 0 }
        if (rawActive.isEmpty()) return

        val preferredSlot = when (navDir) {
            "L", "SL", "U" -> AmapAutoTrafficReceiver.DIR_LEFT
            "R", "SR" -> AmapAutoTrafficReceiver.DIR_RIGHT
            else -> AmapAutoTrafficReceiver.DIR_STRAIGHT
        }

        // 单相位同色同秒（差值 ≤ 1s）自动去重，避免单项圆盘灯同时出现左转+直行
        val active: List<AmapAutoTrafficReceiver.DirLight> = if (rawActive.size >= 2) {
            val firstColor = rawActive.first().color
            val allSameColor = rawActive.all { it.color == firstColor }
            val minSec = rawActive.minOf { it.seconds }
            val maxSec = rawActive.maxOf { it.seconds }
            if (allSameColor && (maxSec - minSec) <= 1) {
                val chosen = rawActive.firstOrNull { it.dir == preferredSlot }
                    ?: rawActive.firstOrNull { it.dir == AmapAutoTrafficReceiver.DIR_STRAIGHT }
                    ?: rawActive.first()
                listOf(chosen)
            } else {
                rawActive.take(3)
            }
        } else {
            rawActive
        }

        val itemW = if (compact) 86f else 102f
        val itemH = if (compact) 32f else 42f
        val gap = if (compact) 5f else 7.5f
        val pad = if (compact) 4.5f else 5.5f
        val totalH = active.size * itemH + (active.size - 1) * gap
        val centerY = if (compact) 308f else 246f
        val startY = centerY - totalH / 2f
        val rightX = if (compact) 418f else 428f
        val dockRect = RectF(
            rightX - itemW - pad,
            startY - pad,
            rightX + pad,
            startY + totalH + pad
        )
        val dockCorner = if (compact) 18f else 23f

        // 1. Sleek dark glass vertical dock + subtle rim
        canvas.drawRoundRect(dockRect, dockCorner, dockCorner, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = (spec.badgeFill and 0x00FFFFFF) or 0xE6000000.toInt()
        })
        canvas.drawRoundRect(dockRect, dockCorner, dockCorner, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 1.6f; color = spec.badgeStroke
        })

        val numP = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
            textAlign = Paint.Align.CENTER
            textScaleX = 0.94f
        }
        val rowBgP = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
        val rowRimP = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 1.0f }
        val haloP = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
        val fillP = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
        val rimP = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 1.2f }

        active.forEachIndexed { idx, item ->
            val iy = startY + idx * (itemH + gap)
            val ix = rightX - itemW
            val col = lightColorInt(item.color)
            val isNavMatch = (item.dir == preferredSlot)
            val rowRect = RectF(ix, iy, rightX, iy + itemH)

            // Inner row capsule: subtly highlighted for the active maneuver direction
            rowBgP.color = if (isNavMatch) {
                (col and 0x00FFFFFF) or 0x26000000
            } else {
                0x14FFFFFF
            }
            canvas.drawRoundRect(rowRect, itemH / 2f, itemH / 2f, rowBgP)
            if (isNavMatch) {
                rowRimP.color = (col and 0x00FFFFFF) or 0x66000000
                canvas.drawRoundRect(rowRect, itemH / 2f, itemH / 2f, rowRimP)
            }

            // v34 Left: glowing filled light circle with refined solid direction arrow INSIDE
            val circleR = (itemH - 6f) / 2f
            val circleCx = ix + circleR + 3f
            val circleCy = iy + itemH / 2f

            haloP.color = (col and 0x00FFFFFF) or 0x44000000
            canvas.drawCircle(circleCx, circleCy, circleR + 2.6f, haloP)

            fillP.color = col
            canvas.drawCircle(circleCx, circleCy, circleR, fillP)

            rimP.color = 0x70FFFFFF
            canvas.drawCircle(circleCx, circleCy, circleR - 0.7f, rimP)

            val aScale = if (compact) 0.66f else 0.84f
            val arrowCol = if (item.color == 3) 0xFF1A1604.toInt() else Color.WHITE
            canvas.save()
            canvas.translate(circleCx, circleCy)
            canvas.scale(aScale, aScale)
            drawDirSignalArrow(canvas, item.dir, 0f, 0f, arrowCol)
            canvas.restore()

            // v34 Right (OUTSIDE circle): large crisp countdown digits matching the traffic light color!
            val secStr = item.seconds.coerceAtMost(999).toString()
            val baseSize = when {
                secStr.length >= 3 -> if (compact) 17.0f else 22.0f
                else -> if (compact) 21.0f else 28.0f
            }
            numP.textSize = baseSize
            numP.color = col
            numP.setShadowLayer(3.0f, 0f, 1.2f, 0xCC000000.toInt())
            val numAreaLeft = circleCx + circleR + 2f
            val numCx = (numAreaLeft + rightX - 3f) / 2f
            val baseline = circleCy - (numP.descent() + numP.ascent()) / 2f
            canvas.drawText(secStr, numCx, baseline, numP)
        }
    }

    /**
     * v32 精修车规级实心矢量方向图标（替代简陋细线箭头）：
     * 饱满粗实心杆身 + 宽翼实心三角箭头 + 圆角过渡，与高德/CarPlay 导航图标同级质感。
     */
    private fun drawDirSignalArrow(canvas: Canvas, dir: Int, x: Float, y: Float, color: Int) {
        val fillP = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            this.color = color
            style = Paint.Style.FILL
            setShadowLayer(2.0f, 0f, 1f, 0x66000000)
        }
        canvas.save()
        canvas.translate(x, y)
        when (dir) {
            AmapAutoTrafficReceiver.DIR_LEFT -> {
                // Solid rounded L-turn shaft + bold filled left-pointing head
                val shaft = Path().apply {
                    moveTo(2.4f, 9.5f)
                    lineTo(6.4f, 9.5f)
                    lineTo(6.4f, -1.8f)
                    quadTo(6.4f, -6.4f, 1.8f, -6.4f)
                    lineTo(-2.2f, -6.4f)
                    lineTo(-2.2f, -2.6f)
                    lineTo(1.2f, -2.6f)
                    quadTo(2.4f, -2.6f, 2.4f, -1.4f)
                    close()
                }
                val head = Path().apply {
                    moveTo(-9.6f, -4.5f)
                    lineTo(-1.4f, -10.2f)
                    lineTo(-1.4f, 1.2f)
                    close()
                }
                canvas.drawPath(shaft, fillP)
                canvas.drawPath(head, fillP)
            }
            AmapAutoTrafficReceiver.DIR_RIGHT -> {
                // Mirrored solid rounded R-turn shaft + bold filled right-pointing head
                val shaft = Path().apply {
                    moveTo(-2.4f, 9.5f)
                    lineTo(-6.4f, 9.5f)
                    lineTo(-6.4f, -1.8f)
                    quadTo(-6.4f, -6.4f, -1.8f, -6.4f)
                    lineTo(2.2f, -6.4f)
                    lineTo(2.2f, -2.6f)
                    lineTo(-1.2f, -2.6f)
                    quadTo(-2.4f, -2.6f, -2.4f, -1.4f)
                    close()
                }
                val head = Path().apply {
                    moveTo(9.6f, -4.5f)
                    lineTo(1.4f, -10.2f)
                    lineTo(1.4f, 1.2f)
                    close()
                }
                canvas.drawPath(shaft, fillP)
                canvas.drawPath(head, fillP)
            }
            else -> {
                // Straight: bold solid vertical shaft + wide filled upward head
                val shaft = RectF(-2.1f, -2.2f, 2.1f, 9.5f)
                val head = Path().apply {
                    moveTo(0f, -10.2f)
                    lineTo(-7.2f, -1.4f)
                    lineTo(7.2f, -1.4f)
                    close()
                }
                canvas.drawRoundRect(shaft, 1.6f, 1.6f, fillP)
                canvas.drawPath(head, fillP)
            }
        }
        canvas.restore()
    }

    private fun drawLaneBar(
        canvas: Canvas,
        lanes: IntArray,
        centerX: Float,
        topY: Float,
        night: Boolean,
        scale: Float = 1.0f
    ) {
        val count = min(lanes.size / 2, 6)
        if (count <= 0) return
        val cellW = min(36f * scale, (210f * scale) / count)
        val cellH = 38f * scale
        val startX = centerX - (cellW * count) / 2f
        val tileFill = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (night) 0xE60B2430.toInt() else 0xE60D3342.toInt()
        }
        val tileEdge = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 1.6f * scale
            color = if (night) 0x9970C8DE.toInt() else 0x8890E0F0.toInt()
        }
        for (i in 0 until count) {
            val bgCode = lanes[i * 2]
            val recCode = lanes[i * 2 + 1]
            val isRec = recCode != 255
            val lx = startX + i * cellW
            val mx = lx + cellW / 2f
            val my = topY + cellH / 2f
            if (isRec) {
                val rect = RectF(lx + 1.8f * scale, topY, lx + cellW - 1.8f * scale, topY + cellH)
                canvas.drawRoundRect(rect, 8f * scale, 8f * scale, tileFill)
                canvas.drawRoundRect(rect, 8f * scale, 8f * scale, tileEdge)
            }
            val code = if (isRec) recCode else bgCode
            drawMiniLaneArrow(canvas, code, mx, my, isRec, scale)
        }
    }

    private fun drawMiniLaneArrow(
        canvas: Canvas,
        code: Int,
        x: Float,
        y: Float,
        recommended: Boolean,
        scale: Float = 1.0f
    ) {
        canvas.save()
        canvas.translate(x, y)
        canvas.scale(scale, scale)
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (recommended) Color.WHITE else 0xB8DCE8EE.toInt()
            style = Paint.Style.STROKE
            strokeWidth = if (recommended) 3.4f else 2.2f
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
        val straight = code in setOf(0, 2, 4, 6, 7, 10, 11, 13, 14)
        val left = code in setOf(1, 2, 6, 7, 9, 11, 14)
        val right = code in setOf(3, 4, 6, 7, 12, 13, 14)
        val uturn = code in setOf(5, 8, 9, 10, 11, 12)

        canvas.drawLine(0f, 11f, 0f, 1f, p)
        if (straight || (!left && !right && !uturn)) {
            canvas.drawLine(0f, 1f, 0f, -10f, p)
            canvas.drawLine(0f, -10f, -4.5f, -5.5f, p)
            canvas.drawLine(0f, -10f, 4.5f, -5.5f, p)
        }
        if (left) {
            canvas.drawLine(0f, 1f, -8f, -5f, p)
            canvas.drawLine(-8f, -5f, -3f, -6f, p)
            canvas.drawLine(-8f, -5f, -6f, 0f, p)
        }
        if (right) {
            canvas.drawLine(0f, 1f, 8f, -5f, p)
            canvas.drawLine(8f, -5f, 3f, -6f, p)
            canvas.drawLine(8f, -5f, 6f, 0f, p)
        }
        if (uturn) {
            val arc = RectF(-10f, -9f, 0f, 1f)
            canvas.drawArc(arc, 180f, 180f, false, p)
            canvas.drawLine(-10f, -4f, -10f, 5f, p)
            canvas.drawLine(-10f, 5f, -13f, 1f, p)
            canvas.drawLine(-10f, 5f, -7f, 1f, p)
        }
        canvas.restore()
    }

    private fun drawRouteTrafficLight(canvas: Canvas, x: Float, y: Float) {
        val r = RectF(x - 8f, y - 15f, x + 8f, y + 15f)
        canvas.drawRoundRect(r, 8f, 8f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xE6101C22.toInt() })
        canvas.drawRoundRect(r, 8f, 8f, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 1.6f; color = 0xCCFFFFFF.toInt()
        })
        canvas.drawCircle(x, y - 8f, 3f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xFFFF3B30.toInt() })
        canvas.drawCircle(x, y, 3f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xFFFFCC00.toInt() })
        canvas.drawCircle(x, y + 8f, 3f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xFF34C759.toInt() })
    }

    private fun drawRightAlertBadge(canvas: Canvas, x: Float, y: Float, label: String, ringCol: Int, night: Boolean, radius: Float = 27f) {
        val s = radius / 27f
        val bgCol = when (ringCol) {
            0xFF30D158.toInt() -> if (night) 0xE6082414.toInt() else 0xE60C321C.toInt()
            0xFFFFD60A.toInt(), 0xFFFF9500.toInt() -> if (night) 0xE6281E06.toInt() else 0xE6362808.toInt()
            else -> if (night) 0xE626080A.toInt() else 0xE6340C10.toInt()
        }
        canvas.drawCircle(x, y, radius, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = bgCol })
        canvas.drawCircle(x, y, radius - 2f * s, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 3.5f * s; color = ringCol
        })
        textPaint.textScaleX = 0.85f
        textPaint.textAlign = Paint.Align.CENTER
        textPaint.textSize = 18.5f * s
        textPaint.color = ringCol
        canvas.drawText(label, x, y + 6.5f * s, textPaint)
        textPaint.textScaleX = 1f
        textPaint.color = Color.WHITE
    }

    private fun drawSpeedLimitBadge(canvas: Canvas, x: Float, y: Float, limit: Int, radius: Float = 24f) {
        val s = radius / 24f
        canvas.drawCircle(x, y, radius, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE })
        canvas.drawCircle(x, y, radius - 2.5f * s, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 5f * s; color = 0xFFE53935.toInt()
        })
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xFF1A1A1A.toInt(); textSize = 20f * s; textAlign = Paint.Align.CENTER
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
        }
        canvas.drawText(limit.toString(), x, y + 7f * s, p)
    }

    private fun drawCarCursor(canvas: Canvas, x: Float, y: Float, spec: Wifi3DPalette.ThemeSpec) {
        val p = Path().apply {
            moveTo(x, y - 20f)
            lineTo(x + 15f, y + 11f)
            lineTo(x, y + 3f)
            lineTo(x - 15f, y + 11f)
            close()
        }
        val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = spec.carFill
            setShadowLayer(8f, 0f, 3f, 0x99000000.toInt())
        }
        val edge = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 2.8f; strokeJoin = Paint.Join.ROUND
            color = spec.carStroke
        }
        canvas.drawPath(p, fill)
        canvas.drawPath(p, edge)
    }

    private fun drawCompassBadge(canvas: Canvas, x: Float, y: Float, rotDeg: Float, night: Boolean) {
        canvas.drawCircle(x, y, 18f, badgeFill)
        canvas.drawCircle(x, y, 18f, badgeStroke)
        canvas.save()
        canvas.translate(x, y)
        canvas.rotate(rotDeg)
        val north = Path().apply { moveTo(0f, -11f); lineTo(4.5f, 0f); lineTo(-4.5f, 0f); close() }
        val south = Path().apply { moveTo(0f, 11f); lineTo(4.5f, 0f); lineTo(-4.5f, 0f); close() }
        canvas.drawPath(north, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xFFFF3B30.toInt() })
        canvas.drawPath(south, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE })
        canvas.restore()
        val nRect = RectF(x - 10f, y + 14f, x + 10f, y + 28f)
        canvas.drawRoundRect(nRect, 6f, 6f, Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (night) 0xE60B202A.toInt() else 0xE6103846.toInt()
        })
        val np = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE; textSize = 11f; textAlign = Paint.Align.CENTER
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
        }
        canvas.drawText("N", x, y + 25f, np)
    }

    private fun drawTurnArrow(canvas: Canvas, dir: String, x: Float, y: Float, scale: Float) {
        canvas.save()
        canvas.translate(x, y)
        canvas.scale(scale, scale)
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            style = Paint.Style.STROKE
            strokeWidth = 12f
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
            setShadowLayer(7f, 1.5f, 3f, 0xDD00121A.toInt())
        }
        val path = Path()
        when (dir) {
            "L", "SL" -> {
                path.moveTo(14f, 36f); path.lineTo(14f, 0f)
                path.quadTo(14f, -16f, -2f, -16f); path.lineTo(-24f, -16f)
                canvas.drawPath(path, p)
                canvas.drawLine(-24f, -16f, -10f, -30f, p)
                canvas.drawLine(-24f, -16f, -10f, -2f, p)
            }
            "R", "SR" -> {
                path.moveTo(-14f, 36f); path.lineTo(-14f, 0f)
                path.quadTo(-14f, -16f, 2f, -16f); path.lineTo(24f, -16f)
                canvas.drawPath(path, p)
                canvas.drawLine(24f, -16f, 10f, -30f, p)
                canvas.drawLine(24f, -16f, 10f, -2f, p)
            }
            "U" -> {
                path.moveTo(14f, 36f); path.lineTo(14f, -10f)
                val arc = RectF(-16f, -28f, 14f, 2f)
                path.arcTo(arc, 0f, -180f, false)
                path.lineTo(-16f, 18f)
                canvas.drawPath(path, p)
                canvas.drawLine(-16f, 18f, -28f, 6f, p)
                canvas.drawLine(-16f, 18f, -4f, 6f, p)
            }
            else -> {
                canvas.drawLine(0f, 36f, 0f, -28f, p)
                canvas.drawLine(0f, -28f, -18f, -10f, p)
                canvas.drawLine(0f, -28f, 18f, -10f, p)
            }
        }
        canvas.restore()
    }

    private fun formatDist(meters: Int): Pair<String, String> {
        val m = meters.coerceAtLeast(0)
        return if (m >= 1000) String.format(Locale.US, "%.1f", m / 1000.0) to "km" else m.toString() to "m"
    }
}
