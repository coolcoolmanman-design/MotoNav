package com.example.motonav

import java.io.ByteArrayOutputStream
import java.util.Arrays
import java.util.zip.Deflater
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * 完整 1:1 移植自 iOS `MapfcEncoder.swift`（S3-Gate M04 A7 双截图楼块掩膜 + FMT_MIX8_DEFLATE fmt 3 混色抗锯齿）：
 * - `buildingMask(plain, withBuildings)`：同一相机位置关楼/开楼两张截图逐像素差分，4 邻接连通块去噪 +
 *   90 百分位楼顶亮度标定，把楼顶 / 亮墙 / 中墙 / 暗墙 / 半透明楼边精确分离；
 * - 保留 4 级抗锯齿混色表（≤256 色）+ 16×16 分块 8bit + raw deflate，bulkType = 14，与圆屏固件 `mapfc.h` 严格对齐。
 */
object MapfcEncoder {
    const val BULK_TYPE = 14
    const val HDR = 44
    const val FMT_MIX8 = 3
    const val BLD_HARD = 6

    private const val BLD_SOFT = 2
    private const val BLD_MIN_PX = 12
    private const val BLD_MIN_SIDE = 3
    private const val BLD_MIN_FILL = 6
    private const val BLD_ROOF_TOL = 0.04f
    private const val BLD_SIDE_FULL = 0.15f
    private const val BLD_MAX_SHARE = 0.6

    private const val SIDE_LIT_MAX = 160
    private const val SIDE_MID_MAX = 224
    private const val MIX_Q = 4

    // 语义类别（与固件 mapfc.h MAPFC_C_* 严格一致）
    private const val CLS_GROUND = 0
    private const val CLS_ROAD_MINOR = 1
    private const val CLS_ROAD = 2
    private const val CLS_ROAD_MAIN = 3
    private const val CLS_GREEN = 5
    private const val CLS_WATER = 6
    private const val CLS_ROOF = 7
    private const val CLS_ROOF_SP = 8
    private const val CLS_SIDE_LIT = 9
    private const val CLS_SIDE_MID = 10
    private const val CLS_SIDE_DARK = 11

    enum class BaseKind { AMAP, GOOGLE_SEMANTIC }

    class M04Shot(
        val plain: IntArray,
        val withBuildings: IntArray,
        val width: Int,
        val height: Int,
        val au: Int,
        val av: Int,
        val mmX: Int,
        val mmY: Int,
        val bearing: Double,
        val pitch: Double,
        val zoom: Double
    )

    data class Meta(
        val tok: Int,
        val frame: Int,
        val xDm: Int,
        val yDm: Int,
        val lat: Double,
        val lon: Double,
        val bearing: Double,
        val mmX: Int,
        val mmY: Int,
        val zoom: Float,
        val tilt: Int,
        val route: Boolean,
        val w: Int,
        val h: Int,
        val au: Int,
        val av: Int
    )

    class BuildingMask(
        val w: Int,
        val h: Int,
        val alpha: ByteArray,
        val dark: ByteArray,
        val count: Int,
        val pixels: Int
    )

    class Encoded(val data: ByteArray, val bldCount: Int, val ncol: Int)

    private fun lum(c: Int): Int =
        ((c shr 16) and 0xFF) * 299 + ((c shr 8) and 0xFF) * 587 + (c and 0xFF) * 114

    private fun chDiff(a: Int, b: Int): Int {
        val dr = abs(((a shr 16) and 0xFF) - ((b shr 16) and 0xFF))
        val dg = abs(((a shr 8) and 0xFF) - ((b shr 8) and 0xFF))
        val db = abs((a and 0xFF) - (b and 0xFF))
        return maxOf(dr, maxOf(dg, db))
    }

    private fun pinkish(c: Int): Boolean = ((c shr 16) and 0xFF) > (c and 0xFF) + 4

    fun buildingMask(plain: IntArray, withBld: IntArray, w: Int, h: Int, hardThreshold: Int = BLD_HARD): BuildingMask? {
        val n = w * h
        if (plain.size != n || withBld.size != n) return null
        val hardTh = hardThreshold.coerceAtLeast(2)
        val d = IntArray(n)
        val hard = BooleanArray(n)
        var hardCount = 0
        for (i in 0 until n) {
            val v = chDiff(plain[i], withBld[i])
            d[i] = v
            if (v >= hardTh) {
                hard[i] = true
                hardCount++
            }
        }
        if (hardCount.toDouble() > n.toDouble() * BLD_MAX_SHARE) return null

        val alpha = ByteArray(n)
        val dark = ByteArray(n)
        val seen = BooleanArray(n)
        val q = IntArray(n)
        var count = 0
        var pixels = 0

        for (s in 0 until n) {
            if (!hard[s] || seen[s]) continue
            var head = 0
            var tail = 0
            q[tail++] = s
            seen[s] = true
            var x0 = s % w
            var x1 = x0
            var y0 = s / w
            var y1 = y0
            while (head < tail) {
                val p = q[head++]
                val x = p % w
                val y = p / w
                if (x < x0) x0 = x
                if (x > x1) x1 = x
                if (y < y0) y0 = y
                if (y > y1) y1 = y
                if (x > 0 && hard[p - 1] && !seen[p - 1]) { seen[p - 1] = true; q[tail++] = p - 1 }
                if (x + 1 < w && hard[p + 1] && !seen[p + 1]) { seen[p + 1] = true; q[tail++] = p + 1 }
                if (y > 0 && hard[p - w] && !seen[p - w]) { seen[p - w] = true; q[tail++] = p - w }
                if (y + 1 < h && hard[p + w] && !seen[p + w]) { seen[p + w] = true; q[tail++] = p + w }
            }
            val bw = x1 - x0 + 1
            val bh = y1 - y0 + 1
            if (tail < BLD_MIN_PX || bw < BLD_MIN_SIDE || bh < BLD_MIN_SIDE || tail * BLD_MIN_FILL < bw * bh) continue
            val ls = IntArray(tail) { k -> lum(withBld[q[k]]) }
            Arrays.sort(ls)
            val roof = maxOf(1, ls[minOf(tail - 1, tail * 9 / 10)])
            for (k in 0 until tail) {
                val p = q[k]
                val r = 1.0f - lum(withBld[p]).toFloat() / roof.toFloat()
                alpha[p] = 255.toByte()
                if (r < BLD_ROOF_TOL) {
                    dark[p] = 0
                } else {
                    val frac = (r / BLD_SIDE_FULL).coerceIn(0.35f, 1.0f)
                    dark[p] = (frac * 255.0f).roundToInt().coerceIn(0, 255).toByte()
                }
            }
            count++
            pixels += tail
        }

        // 软边缘过渡像素
        for (y in 0 until h) {
            for (x in 0 until w) {
                val p = y * w + x
                if ((alpha[p].toInt() and 0xFF) != 0 || d[p] < BLD_SOFT) continue
                var nb = -1
                for (dy in -1..1) {
                    val yy = y + dy
                    if (yy < 0 || yy >= h) continue
                    for (dx in -1..1) {
                        val xx = x + dx
                        if (xx < 0 || xx >= w) continue
                        val o = yy * w + xx
                        if ((alpha[o].toInt() and 0xFF) == 255) nb = o
                    }
                }
                if (nb < 0) continue
                val aVal = (d[p] * 255 / (2 * hardTh)).coerceIn(1, 254)
                alpha[p] = aVal.toByte()
                dark[p] = dark[nb]
            }
        }
        return BuildingMask(w, h, alpha, dark, count, pixels)
    }

    private fun mixPure(c: Int): Int = c or (c shl 4)
    private fun mixOf(a: Int, b: Int, q: Int): Int {
        if (a == b || q <= 0) return mixPure(a)
        if (q >= MIX_Q) return mixPure(b)
        return if (a < b) (a or (b shl 4) or (q shl 8)) else (b or (a shl 4) or ((MIX_Q - q) shl 8))
    }
    private fun mixA(m: Int): Int = m and 15
    private fun mixB(m: Int): Int = (m shr 4) and 15
    private fun mixQVal(m: Int): Int = m shr 8
    private fun mixMain(m: Int): Int = if (mixQVal(m) * 2 <= MIX_Q) mixA(m) else mixB(m)

    private fun buildMixTable(mix: IntArray): Pair<IntArray, ByteArray> {
        var levels = MIX_Q
        val n = mix.size
        val keyOf = IntArray(n)
        while (true) {
            val code = HashMap<Int, Int>(256)
            for (i in 0 until n) {
                val m = mix[i]
                val q = (mixQVal(m) * levels + MIX_Q / 2) / MIX_Q
                val k = mixOf(mixA(m), mixB(m), q * MIX_Q / levels)
                keyOf[i] = k
                if (!code.containsKey(k)) code[k] = code.size
            }
            if (code.size <= 256 || levels == 1) {
                val table = IntArray(code.size)
                for ((k, idx) in code) {
                    val low = mixA(k) or (mixB(k) shl 4)
                    val high = minOf(255, mixQVal(k) * 256 / MIX_Q)
                    table[idx] = low or (high shl 8)
                }
                val outIdx = ByteArray(n) { i -> (code[keyOf[i]] ?: 0).toByte() }
                return table to outIdx
            }
            levels /= 2
        }
    }

    /** Google 标准浅色无标签底图 4 类语义分类（与 iOS GmsCaptureHost.classifyGoogleSemanticBase 一致） */
    fun classifyGoogleSemanticBase(pixels: IntArray, w: Int, h: Int): ByteArray {
        val out = ByteArray(w * h)
        for (i in 0 until w * h) {
            val p = pixels[i]
            val r = (p shr 16) and 255
            val g = (p shr 8) and 255
            val b = p and 255
            out[i] = when {
                b >= 175 && b - r >= 22 && b >= g -> MapGeo.PX_WATER.toByte()
                g >= 175 && g - r >= 10 && g - b >= 8 -> MapGeo.PX_PARK.toByte()
                (r >= 248 && g >= 248 && b >= 248) || (r >= 235 && g >= 180 && r - b >= 35) -> MapGeo.PX_ROAD.toByte()
                else -> MapGeo.PX_BLOCK.toByte()
            }
        }
        return out
    }

    fun encodeM04(
        plain: IntArray,
        withBuildings: IntArray,
        w: Int,
        h: Int,
        meta: Meta,
        hardThreshold: Int = BLD_HARD,
        baseKind: BaseKind = BaseKind.AMAP
    ): Encoded? {
        if (w <= 0 || h <= 0 || w > 640 || h > 640 || w * h > 640 * 512) return null
        val n = w * h
        if (plain.size != n || withBuildings.size != n) return null

        val mask = buildingMask(plain, withBuildings, w, h, hardThreshold)
        val basePixels = if (mask != null) plain else withBuildings

        val baseRaw: ByteArray = when (baseKind) {
            BaseKind.AMAP -> MapGeo.classifyAmapBase(basePixels, w, h)
            BaseKind.GOOGLE_SEMANTIC -> classifyGoogleSemanticBase(basePixels, w, h)
        }
        val baseCls = IntArray(n)
        for (i in 0 until n) {
            if (((basePixels[i] ushr 24) and 0xFF) < 200) {
                baseCls[i] = CLS_GROUND
                continue
            }
            baseCls[i] = when (baseRaw[i].toInt() and 3) {
                MapGeo.PX_ROAD -> CLS_ROAD
                MapGeo.PX_PARK -> CLS_GREEN
                MapGeo.PX_WATER -> CLS_WATER
                else -> CLS_GROUND
            }
        }

        val mix = IntArray(n)
        for (y in 0 until h) {
            val row = y * w
            for (x in 0 until w) {
                val i = row + x
                val c = baseCls[i]
                val isRoadBody = (c == CLS_ROAD_MINOR || c == CLS_ROAD || c == CLS_ROAD_MAIN)
                var diffCls = -1
                var diffCnt = 0
                if (x > 0) { val o = baseCls[i - 1]; if (o != c) { diffCls = o; diffCnt++ } }
                if (x + 1 < w) { val o = baseCls[i + 1]; if (o != c) { diffCls = o; diffCnt++ } }
                if (y > 0) { val o = baseCls[i - w]; if (o != c) { diffCls = o; diffCnt++ } }
                if (y + 1 < h) { val o = baseCls[i + w]; if (o != c) { diffCls = o; diffCnt++ } }
                mix[i] = if (!isRoadBody && diffCls >= 0 && diffCnt > 0) {
                    mixOf(c, diffCls, minOf(MIX_Q / 2, diffCnt))
                } else {
                    mixPure(c)
                }
            }
        }

        if (mask != null) {
            for (i in 0 until n) {
                val a = mask.alpha[i].toInt() and 0xFF
                if (a == 0) continue
                val dk = mask.dark[i].toInt() and 0xFF
                val c = when {
                    dk == 0 -> if (pinkish(withBuildings[i])) CLS_ROOF_SP else CLS_ROOF
                    dk < SIDE_LIT_MAX -> CLS_SIDE_LIT
                    dk < SIDE_MID_MAX -> CLS_SIDE_MID
                    else -> CLS_SIDE_DARK
                }
                mix[i] = mixOf(mixMain(mix[i]), c, (a * MIX_Q + 127) / 255)
            }
        }

        val (table, idx) = buildMixTable(mix)
        val packed = pack8(idx, w, h)
        val z = deflateRaw(packed) ?: return null

        val out = ByteArrayOutputStream(HDR + table.size * 2 + z.size)
        fun u8(v: Int) { out.write(v and 0xFF) }
        fun u16(v: Int) { u8(v); u8(v ushr 8) }
        fun i32(v: Int) { u16(v and 0xFFFF); u16((v ushr 16) and 0xFFFF) }

        u8(HDR); u8(FMT_MIX8); u16(meta.tok); u16(meta.frame)
        i32(meta.xDm); i32(meta.yDm)
        i32((meta.lat * 1e7).roundToInt()); i32((meta.lon * 1e7).roundToInt())
        val brg10 = (((meta.bearing % 360.0 + 360.0) % 360.0) * 10.0).roundToInt() % 3600
        u16(brg10)
        u16(meta.mmX.coerceIn(1, 0xFFFF)); u16(meta.mmY.coerceIn(1, 0xFFFF))
        u16((meta.zoom * 100f).roundToInt())
        u8(meta.tilt); u8(if (meta.route) 1 else 0)
        u16(w); u16(h); u16(meta.au); u16(meta.av)
        u16(table.size); u16(0)
        for (entry in table) u16(entry)
        out.write(z)
        return Encoded(out.toByteArray(), mask?.count ?: 0, table.size)
    }

    private fun pack8(idx: ByteArray, w: Int, h: Int): ByteArray {
        val out = ByteArray(w * h)
        for (v in 0 until h) {
            val row = v * w
            for (u in 0 until w) {
                val ub = u and 15.inv()
                val vb = v and 15.inv()
                val tw = minOf(w - ub, 16)
                val bh = minOf(h - vb, 16)
                out[vb * w + ub * bh + (v and 15) * tw + (u and 15)] = idx[row + u]
            }
        }
        return out
    }

    private fun deflateRaw(data: ByteArray): ByteArray? {
        if (data.isEmpty()) return null
        val def = Deflater(Deflater.DEFAULT_COMPRESSION, true) // nowrap=true -> raw deflate
        return try {
            def.setInput(data)
            def.finish()
            val out = ByteArrayOutputStream(data.size / 4 + 64)
            val buf = ByteArray(4096)
            while (!def.finished()) {
                val n = def.deflate(buf)
                if (n <= 0) break
                out.write(buf, 0, n)
            }
            out.toByteArray().takeIf { it.isNotEmpty() }
        } finally {
            def.end()
        }
    }
}
