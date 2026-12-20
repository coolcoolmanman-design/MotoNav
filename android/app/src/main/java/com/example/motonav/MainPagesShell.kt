package com.example.motonav

import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.os.Bundle
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import kotlin.math.cos
import kotlin.math.sin

/**
 * Adaptive 5-page navigation shell (v37 foldable upgrade):
 * - Compact width (< 600dp, folded cover screen / phone): 5-tab bottom bar + full-width content.
 * - Expanded width (>= 600dp, unfolded Samsung Fold 8 / wide foldable / tablet):
 *   Left vertical Navigation Rail (88dp) + centered content pane (max 760dp width).
 * - Switches dynamically on configuration change without losing tab selection or scroll position.
 */
class MainPagesShell(
    private val activity: AppCompatActivity,
    saved: Bundle?,
    private val build: (Int) -> View,
    private val onSelected: (Int) -> Unit
) : LinearLayout(activity) {
    private val S = NavStyle
    private fun dp(v: Int) = S.dpi(activity, v)
    private val titles = listOf("首页搜索", "圆屏显示", "导航语音", "圆屏设置", "地图 Key")
    private val host = FrameLayout(activity)
    private val navigation = LinearLayout(activity).apply {
        setBackgroundColor(S.CARD_SOLID)
        elevation = S.dp(activity, 10f)
    }
    private val pages = arrayOfNulls<ScrollView>(5)
    private val pageContainers = arrayOfNulls<FrameLayout>(5)
    private val restoreY = saved?.getIntArray("main_page_scroll")?.takeIf { it.size == 5 } ?: IntArray(5)
    private val tabs = ArrayList<LinearLayout>()
    private val icons = ArrayList<PageIcon>()
    private val labels = ArrayList<TextView>()
    private val indicators = ArrayList<FrameLayout>()
    var selectedPage = 0; private set
    private var railMode: Boolean? = null

    init {
        setBackgroundColor(S.BG)
        WindowCompat.setDecorFitsSystemWindows(activity.window, false)
        titles.forEachIndexed { index, title ->
            val tab = LinearLayout(activity).apply {
                orientation = VERTICAL; gravity = Gravity.CENTER; isFocusable = true
                contentDescription = title; minimumHeight = dp(58)
                setOnClickListener { showPage(index) }
            }
            val indicator = FrameLayout(activity)
            val icon = PageIcon(index)
            indicator.addView(icon, FrameLayout.LayoutParams(dp(23), dp(23), Gravity.CENTER))
            tab.addView(indicator, LayoutParams(dp(48), dp(30)))
            val label = TextView(activity).apply {
                text = title; textSize = 11.5f; setTextColor(S.SUB); gravity = Gravity.CENTER
                isSingleLine = true; includeFontPadding = false; setPadding(0, dp(4), 0, 0)
            }
            tab.addView(label, LayoutParams(-1, -2))
            tabs += tab; icons += icon; labels += label; indicators += indicator
        }
        applyAdaptiveLayout(resources.configuration)
        ViewCompat.setOnApplyWindowInsetsListener(this) { view, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            val ime = insets.getInsets(WindowInsetsCompat.Type.ime())
            view.setPadding(bars.left, bars.top, bars.right, maxOf(bars.bottom, ime.bottom))
            insets
        }
    }

    private fun isExpanded(cfg: Configuration): Boolean = cfg.screenWidthDp >= 600

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        applyAdaptiveLayout(newConfig)
    }

    private fun applyAdaptiveLayout(cfg: Configuration) {
        val wantRail = isExpanded(cfg)
        if (railMode == wantRail) {
            updatePageMaxWidths(cfg)
            return
        }
        railMode = wantRail
        removeAllViews()
        navigation.removeAllViews()

        if (wantRail) {
            // Left vertical Navigation Rail for unfolded Fold 8 / wide foldables
            orientation = HORIZONTAL
            navigation.orientation = VERTICAL
            navigation.gravity = Gravity.CENTER_HORIZONTAL or Gravity.TOP
            navigation.setPadding(dp(8), dp(20), dp(8), dp(16))
            tabs.forEach { tab ->
                navigation.addView(tab, LayoutParams(-1, dp(72)).apply { bottomMargin = dp(6) })
            }
            addView(navigation, LayoutParams(dp(88), -1))
            addView(host, LayoutParams(0, -1, 1f))
        } else {
            // Classic bottom horizontal bar for folded cover screen / standard phones
            orientation = VERTICAL
            navigation.orientation = HORIZONTAL
            navigation.gravity = Gravity.CENTER_VERTICAL
            navigation.setPadding(dp(5), dp(5), dp(5), dp(5))
            tabs.forEach { tab ->
                navigation.addView(tab, LayoutParams(0, dp(58), 1f))
            }
            addView(host, LayoutParams(-1, 0, 1f))
            addView(navigation, LayoutParams(-1, -2))
        }
        updatePageMaxWidths(cfg)
    }

    private fun updatePageMaxWidths(cfg: Configuration) {
        val maxContentPx = if (isExpanded(cfg)) dp(760) else ViewGroup.LayoutParams.MATCH_PARENT
        pageContainers.forEach { wrapper ->
            val child = wrapper?.getChildAt(0) ?: return@forEach
            val lp = child.layoutParams as? FrameLayout.LayoutParams ?: return@forEach
            val availPx = if (isExpanded(cfg)) ((cfg.screenWidthDp - 88) * resources.displayMetrics.density).toInt() else -1
            val targetW = if (isExpanded(cfg) && availPx > maxContentPx) maxContentPx else ViewGroup.LayoutParams.MATCH_PARENT
            if (lp.width != targetW || lp.gravity != Gravity.CENTER_HORIZONTAL) {
                lp.width = targetW
                lp.gravity = Gravity.CENTER_HORIZONTAL
                child.layoutParams = lp
            }
        }
    }

    fun showPage(index: Int) {
        if (index !in 0..4) return
        pages[selectedPage]?.visibility = GONE
        selectedPage = index
        val page = pages[index] ?: ScrollView(activity).apply {
            id = View.generateViewId(); isFillViewport = true; clipToPadding = true
            val content = build(index)
            val wrapper = FrameLayout(activity)
            val isWide = isExpanded(resources.configuration)
            val maxW = if (isWide) dp(760) else ViewGroup.LayoutParams.MATCH_PARENT
            wrapper.addView(content, FrameLayout.LayoutParams(maxW, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER_HORIZONTAL))
            addView(wrapper, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            pageContainers[index] = wrapper
            host.addView(this, FrameLayout.LayoutParams(-1, -1)); pages[index] = this
            updatePageMaxWidths(resources.configuration)
            post { scrollTo(0, restoreY[index]) }
        }
        page.visibility = VISIBLE
        tabs.forEachIndexed { i, tab ->
            val selected = i == index; tab.isSelected = selected
            labels[i].setTextColor(if (selected) S.PINK else S.SUB)
            labels[i].typeface = if (selected) S.BOLD else S.MEDIUM
            indicators[i].background = if (selected) S.round(activity, 0xFF351E38.toInt(), 14f) else null
            icons[i].active = selected
        }
        onSelected(index)
    }

    fun save(out: Bundle) {
        out.putInt("main_page_selected", selectedPage)
        out.putIntArray("main_page_scroll", IntArray(5) { pages[it]?.scrollY ?: restoreY[it] })
    }

    private inner class PageIcon(private val index: Int) : View(activity) {
        var active = false
            set(value) { if (field != value) { field = value; invalidate() } }
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = 1.8f; strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
        }
        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            canvas.save(); canvas.scale(width / 24f, height / 24f); paint.color = if (active) S.PINK else S.SUB
            fun line(x1: Float, y1: Float, x2: Float, y2: Float) = canvas.drawLine(x1, y1, x2, y2, paint)
            when (index) {
                0 -> {
                    canvas.drawPath(Path().apply { moveTo(3f, 10f); lineTo(12f, 3f); lineTo(21f, 10f) }, paint)
                    canvas.drawPath(Path().apply { moveTo(6f, 9f); lineTo(6f, 21f); lineTo(18f, 21f); lineTo(18f, 9f) }, paint)
                    canvas.drawPath(Path().apply { moveTo(10f, 21f); lineTo(10f, 14f); lineTo(14f, 14f); lineTo(14f, 21f) }, paint)
                }
                1 -> {
                    canvas.drawCircle(12f, 12f, 9f, paint)
                    canvas.drawPath(Path().apply { moveTo(7f, 16f); lineTo(10f, 13f); lineTo(14f, 14f); lineTo(17f, 8f) }, paint)
                    canvas.drawCircle(17f, 8f, 1f, paint)
                }
                2 -> {
                    canvas.drawPath(Path().apply { moveTo(4f, 9f); lineTo(8f, 9f); lineTo(12f, 5f); lineTo(12f, 19f); lineTo(8f, 15f); lineTo(4f, 15f); close() }, paint)
                    canvas.drawArc(RectF(10f, 7f, 20f, 17f), -55f, 110f, false, paint)
                    canvas.drawArc(RectF(7f, 3f, 24f, 21f), -50f, 100f, false, paint)
                }
                3 -> {
                    canvas.drawCircle(12f, 12f, 6.5f, paint); canvas.drawCircle(12f, 12f, 2.5f, paint)
                    repeat(8) { val a = it * Math.PI / 4; line((12 + 6.5 * cos(a)).toFloat(), (12 + 6.5 * sin(a)).toFloat(), (12 + 9 * cos(a)).toFloat(), (12 + 9 * sin(a)).toFloat()) }
                }
                4 -> {
                    canvas.drawCircle(8f, 8f, 4.5f, paint); line(11f, 11f, 21f, 21f)
                    line(16f, 16f, 19f, 13f); line(19f, 19f, 22f, 16f)
                }
            }
            canvas.restore()
        }
    }
}
