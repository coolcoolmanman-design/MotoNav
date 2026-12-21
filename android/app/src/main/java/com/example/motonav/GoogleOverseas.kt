package com.example.motonav

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.roundToInt
import kotlin.math.tan

/**
 * v37：移植自 iOS 0.16.2.221 海外导航（仅保留 Google 引擎，移除 Apple 引擎）。
 * - 算路：Google Routes API v2（computeRoutes，WGS-84，支持 TWO_WHEELER/DRIVE、多备选路线、原生转向枚举、过路费与路况段）
 * - 搜索：Google Places API (New) Text Search，自动兼容 Geocoding API 兜底
 * - 栅格预览/底图：Google Static Maps API（原版/卫星/极简语义去字）
 * - 兜底：若未填 Google Key 或 Routes 失败，可选 OSRM 全球路网（免 Key，WGS-84）
 * - 输出直接收敛为现有 [WebMotorRoute]（WGS-84），复用 [WebMotorGuide] 与圆屏 BLE 协议，零固件改动。
 */
object GoogleOverseas {
    private const val UA = "MotoNav-Android/8.3.41 (Overseas-Google)"
    private const val ROUTES_ENDPOINT = "https://routes.googleapis.com/directions/v2:computeRoutes"
    private const val PLACES_SEARCH_ENDPOINT = "https://places.googleapis.com/v1/places:searchText"
    private const val STATIC_MAPS_ENDPOINT = "https://maps.googleapis.com/maps/api/staticmap"

    data class PlaceResult(val name: String, val address: String, val lat: Double, val lng: Double, val placeId: String = "")
    data class TrafficInterval(val startIdx: Int, val endIdx: Int, val status: Int) // 1=normal, 2=slow, 3=jam
    data class RouteMeta(
        val description: String = "",
        val tollText: String = "",
        val warnings: List<String> = emptyList(),
        val trafficIntervals: List<TrafficInterval> = emptyList()
    )
    data class RouteResult(val routes: List<WebMotorRoute>, val sourceLabel: String)

    private val routeMetaMap = java.util.concurrent.ConcurrentHashMap<String, RouteMeta>()
    fun metaFor(routeKey: String): RouteMeta = routeMetaMap[routeKey] ?: RouteMeta()

    // ================= 1. 算路：Google Routes API v2 =================

    fun loadRoutes(ctx: Context, request: MotorRequest, twoWheeler: Boolean = false, allowOsrmFallback: Boolean = true): RouteResult {
        val key = Keys.google(ctx)
        if (key.isNotEmpty()) {
            val mode = if (twoWheeler) "TWO_WHEELER" else "DRIVE"
            try {
                val routes = fetchGoogleRoutes(key, request, mode)
                if (routes.isNotEmpty()) {
                    return RouteResult(routes, if (twoWheeler) "Google 摩托" else "Google 驾车")
                }
            } catch (e: Exception) {
                if (twoWheeler) {
                    // 部分地区 Google Routes 不支持 TWO_WHEELER，自动回退 DRIVE
                    try {
                        val fallbackDrive = fetchGoogleRoutes(key, request, "DRIVE")
                        if (fallbackDrive.isNotEmpty()) {
                            return RouteResult(fallbackDrive, "Google 驾车（摩托不可用已切换）")
                        }
                    } catch (_: Exception) {}
                }
                if (!allowOsrmFallback) throw e
                val osrm = runCatching { fetchOsrmFallback(request) }.getOrNull()
                if (!osrm.isNullOrEmpty()) return RouteResult(osrm, "OSRM 兜底（Google 异常：${e.message}）")
                throw e
            }
        }
        if (allowOsrmFallback) {
            val osrm = fetchOsrmFallback(request)
            if (osrm.isNotEmpty()) return RouteResult(osrm, if (key.isEmpty()) "OSRM 全球路网（未填 Google Key）" else "OSRM 兜底")
        }
        throw IllegalStateException("请先在「地图 Key → Google 海外导航」填写 Google Maps API Key")
    }

    private fun fetchGoogleRoutes(key: String, request: MotorRequest, travelMode: String): List<WebMotorRoute> {
        val body = JSONObject().apply {
            put("origin", latLngWaypoint(request.start.lat, request.start.lng))
            put("destination", latLngWaypoint(request.end.lat, request.end.lng))
            if (request.vias.isNotEmpty()) {
                put("intermediates", JSONArray().apply {
                    request.vias.forEach { put(latLngWaypoint(it.lat, it.lng)) }
                })
            }
            put("travelMode", travelMode)
            put("routingPreference", "TRAFFIC_AWARE")
            put("computeAlternativeRoutes", true)
            put("languageCode", "zh-CN")
            put("units", "METRIC")
        }
        val fieldMask = listOf(
            "routes.duration",
            "routes.distanceMeters",
            "routes.description",
            "routes.warnings",
            "routes.polyline.encodedPolyline",
            "routes.travelAdvisory.tollInfo",
            "routes.travelAdvisory.speedReadingIntervals",
            "routes.legs.steps.distanceMeters",
            "routes.legs.steps.staticDuration",
            "routes.legs.steps.endLocation",
            "routes.legs.steps.navigationInstruction"
        ).joinToString(",")

        val conn = (URL(ROUTES_ENDPOINT).openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            connectTimeout = 15000
            readTimeout = 25000
            doOutput = true
            setRequestProperty("Content-Type", "application/json; charset=UTF-8")
            setRequestProperty("X-Goog-Api-Key", key)
            setRequestProperty("X-Goog-FieldMask", fieldMask)
            setRequestProperty("User-Agent", UA)
        }
        conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
        val code = conn.responseCode
        val raw = readStream(if (code in 200..299) conn.inputStream else conn.errorStream)
        conn.disconnect()
        if (code != 200) throw IllegalStateException(formatGoogleError(code, raw))

        val json = JSONObject(raw)
        val arr = json.optJSONArray("routes") ?: throw IllegalStateException("Google Routes 未找到路线")
        val out = ArrayList<WebMotorRoute>()
        for (i in 0 until minOf(arr.length(), 5)) {
            val r = arr.optJSONObject(i) ?: continue
            parseGoogleRoute(r, request, travelMode == "TWO_WHEELER")?.let { out.add(it) }
        }
        return out
    }

    private fun latLngWaypoint(lat: Double, lng: Double): JSONObject = JSONObject().put(
        "location", JSONObject().put(
            "latLng", JSONObject().put("latitude", lat).put("longitude", lng)
        )
    )

    private fun formatGoogleError(code: Int, raw: String): String {
        val msg = runCatching {
            val e = JSONObject(raw).optJSONObject("error")
            e?.optString("message").orEmpty().ifBlank { e?.optString("status").orEmpty() }
        }.getOrDefault("")
        return when (code) {
            400 -> "Google Routes 参数错误：$msg"
            403 -> "Google Key 无效或未启用 Routes API：$msg"
            429 -> "Google Key 超额或未开通结算：$msg"
            500, 503 -> "Google Routes 暂时不可用：$msg"
            else -> "Google Routes 失败($code)：$msg"
        }
    }

    private fun parseGoogleRoute(route: JSONObject, request: MotorRequest, isTwoWheeler: Boolean): WebMotorRoute? {
        val encoded = route.optJSONObject("polyline")?.optString("encodedPolyline").orEmpty()
        val pts = decodePolyline(encoded)
        if (pts.size < 2) return null
        val seconds = parseDurationSeconds(route.optString("duration"))
        val meters = route.optInt("distanceMeters", 0)
        val steps = ArrayList<MotorStep>()
        var searchFrom = 0
        val legs = route.optJSONArray("legs")
        if (legs != null) {
            for (li in 0 until legs.length()) {
                val legSteps = legs.optJSONObject(li)?.optJSONArray("steps") ?: continue
                for (si in 0 until legSteps.length()) {
                    val s = legSteps.optJSONObject(si) ?: continue
                    val endLoc = s.optJSONObject("endLocation")?.optJSONObject("latLng") ?: continue
                    val eLat = endLoc.optDouble("latitude", Double.NaN)
                    val eLng = endLoc.optDouble("longitude", Double.NaN)
                    if (eLat.isNaN() || eLng.isNaN()) continue
                    var best = searchFrom
                    var bestD = Double.MAX_VALUE
                    for (idx in searchFrom until pts.size) {
                        val dLat = pts[idx][0] - eLat
                        val dLng = pts[idx][1] - eLng
                        val d = dLat * dLat + dLng * dLng
                        if (d < bestD) { bestD = d; best = idx }
                    }
                    if (best > searchFrom || si == 0) {
                        val nav = s.optJSONObject("navigationInstruction")
                        val rawInstr = nav?.optString("instructions").orEmpty().replace(Regex("\\s+"), " ").trim()
                        val maneuver = nav?.optString("maneuver").orEmpty().uppercase()
                        val actionCn = mapGoogleManeuverAction(maneuver)
                        val road = rawInstr.take(36)
                        val distM = s.optInt("distanceMeters", 0)
                        val durS = parseDurationSeconds(s.optString("staticDuration"))
                        val startIdx = searchFrom.coerceIn(0, pts.lastIndex)
                        val endIdx = best.coerceIn(startIdx, pts.lastIndex)
                        steps.add(MotorStep(
                            instruction = if (rawInstr.isNotEmpty()) rawInstr else actionCn,
                            road = road,
                            action = actionCn,
                            distance = distM,
                            duration = durS,
                            lights = 0,
                            startIndex = startIdx,
                            endIndex = endIdx
                        ))
                        searchFrom = endIdx
                    }
                }
            }
        }
        if (steps.isEmpty()) {
            steps.add(MotorStep("沿路线行驶", "", "直行", meters, seconds, 0, 0, pts.lastIndex))
        }
        val tag = if (isTwoWheeler) "google-moto-" else "google-drive-"
        val key = tag + java.util.UUID.randomUUID()
        // 解析 Google Routes API v2 附加信息：描述、过路费、警示、实时路况分段
        val desc = route.optString("description").trim()
        val warningsList = ArrayList<String>()
        route.optJSONArray("warnings")?.let { wa ->
            for (wi in 0 until wa.length()) {
                val w = wa.optString(wi).trim()
                if (w.isNotEmpty() && !warningsList.contains(w)) warningsList.add(w)
            }
        }
        var tollStr = ""
        val intervals = ArrayList<TrafficInterval>()
        route.optJSONObject("travelAdvisory")?.let { adv ->
            adv.optJSONObject("tollInfo")?.optJSONArray("estimatedPrice")?.optJSONObject(0)?.let { p0 ->
                val cur = p0.optString("currencyCode")
                val units = p0.optString("units", "0")
                val nanos = p0.optInt("nanos", 0)
                tollStr = if (nanos > 0) "$cur $units.%02d".format(nanos / 10_000_000) else "$cur $units"
            }
            adv.optJSONArray("speedReadingIntervals")?.let { arr ->
                for (ii in 0 until arr.length()) {
                    val iv = arr.optJSONObject(ii) ?: continue
                    val sIdx = iv.optInt("startPolylinePointIndex", 0).coerceIn(0, pts.lastIndex)
                    val eIdx = iv.optInt("endPolylinePointIndex", sIdx).coerceIn(sIdx, pts.lastIndex)
                    val st = when (iv.optString("speed").uppercase()) {
                        "SLOW" -> 2
                        "TRAFFIC_JAM" -> 3
                        else -> 1
                    }
                    if (eIdx > sIdx && st >= 2) {
                        intervals.add(TrafficInterval(sIdx, eIdx, st))
                    }
                }
            }
        }
        routeMetaMap[key] = RouteMeta(desc, tollStr.trim(), warningsList, intervals)
        return WebMotorRoute(
            request = request,
            points = pts,
            steps = steps,
            distance = meters,
            seconds = seconds,
            lights = 0,
            key = key
        )
    }

    /** 与 iOS 0.16.2.214 一致：Google Routes API v2 原生 maneuver 枚举 → 中文动作词（含环岛/匝道/掉头）。 */
    private fun mapGoogleManeuverAction(m: String): String = when (m) {
        "TURN_LEFT", "TURN_SHARP_LEFT" -> "左转"
        "TURN_SLIGHT_LEFT", "RAMP_LEFT", "FORK_LEFT", "KEEP_LEFT" -> "向左前方"
        "TURN_RIGHT", "TURN_SHARP_RIGHT" -> "右转"
        "TURN_SLIGHT_RIGHT", "RAMP_RIGHT", "FORK_RIGHT", "KEEP_RIGHT" -> "向右前方"
        "UTURN_LEFT", "UTURN_RIGHT" -> "掉头"
        "ROUNDABOUT_LEFT" -> "左转"
        "ROUNDABOUT_RIGHT" -> "右转"
        else -> "直行"
    }

    private fun parseDurationSeconds(s: String): Int {
        val idx = s.indexOf('s')
        if (idx <= 0) return 0
        return s.substring(0, idx).toDoubleOrNull()?.roundToInt() ?: 0
    }

    // ================= 2. 免 Key 兜底：OSRM 全球路网（WGS-84） =================

    private fun fetchOsrmFallback(request: MotorRequest): List<WebMotorRoute> {
        val coords = ArrayList<MotorPoint>()
        coords.add(request.start)
        coords.addAll(request.vias)
        coords.add(request.end)
        val coordStr = coords.joinToString(";") { "%.6f,%.6f".format(java.util.Locale.US, it.lng, it.lat) }
        val url = "https://router.project-osrm.org/route/v1/driving/$coordStr?overview=full&geometries=polyline&steps=true&alternatives=true"
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            connectTimeout = 15000
            readTimeout = 20000
            setRequestProperty("User-Agent", UA)
        }
        val code = conn.responseCode
        val raw = readStream(if (code in 200..299) conn.inputStream else conn.errorStream)
        conn.disconnect()
        if (code != 200) throw IllegalStateException("OSRM 请求失败($code)")
        val json = JSONObject(raw)
        if (json.optString("code") != "Ok") throw IllegalStateException("OSRM 未找到路线")
        val arr = json.optJSONArray("routes") ?: return emptyList()
        val out = ArrayList<WebMotorRoute>()
        for (i in 0 until minOf(arr.length(), 5)) {
            val r = arr.optJSONObject(i) ?: continue
            val pts = decodePolyline(r.optString("geometry"))
            if (pts.size < 2) continue
            val meters = r.optDouble("distance", 0.0).roundToInt()
            val seconds = r.optDouble("duration", 0.0).roundToInt()
            val steps = ArrayList<MotorStep>()
            var searchFrom = 0
            val legs = r.optJSONArray("legs")
            if (legs != null) {
                for (li in 0 until legs.length()) {
                    val lSteps = legs.optJSONObject(li)?.optJSONArray("steps") ?: continue
                    for (si in 0 until lSteps.length()) {
                        val s = lSteps.optJSONObject(si) ?: continue
                        val road = s.optString("name").ifBlank { s.optString("ref") }.trim()
                        val mObj = s.optJSONObject("maneuver")
                        val mod = mObj?.optString("modifier").orEmpty().lowercase()
                        val action = when {
                            "uturn" in mod -> "掉头"
                            "slight left" in mod -> "向左前方"
                            "slight right" in mod -> "向右前方"
                            "left" in mod -> "左转"
                            "right" in mod -> "右转"
                            else -> "直行"
                        }
                        val loc = mObj?.optJSONArray("location")
                        var endIdx = searchFrom
                        if (loc != null && loc.length() >= 2) {
                            val lon = loc.optDouble(0); val lat = loc.optDouble(1)
                            var bestD = Double.MAX_VALUE
                            for (idx in searchFrom until pts.size) {
                                val dLat = pts[idx][0] - lat; val dLng = pts[idx][1] - lon
                                val d = dLat * dLat + dLng * dLng
                                if (d < bestD) { bestD = d; endIdx = idx }
                            }
                        }
                        val startIdx = searchFrom.coerceIn(0, pts.lastIndex)
                        val clampedEnd = endIdx.coerceIn(startIdx, pts.lastIndex)
                        steps.add(MotorStep(
                            instruction = if (road.isNotEmpty()) "$action $road" else action,
                            road = road,
                            action = action,
                            distance = s.optDouble("distance", 0.0).roundToInt(),
                            duration = s.optDouble("duration", 0.0).roundToInt(),
                            lights = 0,
                            startIndex = startIdx,
                            endIndex = clampedEnd
                        ))
                        searchFrom = clampedEnd
                    }
                }
            }
            if (steps.isEmpty()) steps.add(MotorStep("沿路线行驶", "", "直行", meters, seconds, 0, 0, pts.lastIndex))
            out.add(WebMotorRoute(request, pts, steps, meters, seconds, 0, "osrm-" + java.util.UUID.randomUUID()))
        }
        return out
    }

    // ================= 3. 地点搜索：Google Places API (New) + Geocoding 兜底 =================

    fun searchPlaces(ctx: Context, query: String, biasLat: Double = 0.0, biasLng: Double = 0.0): List<PlaceResult> {
        val q = query.trim()
        if (q.isEmpty()) return emptyList()
        val key = Keys.google(ctx)
        if (key.isNotEmpty()) {
            runCatching { return searchGooglePlaces(key, q, biasLat, biasLng) }
            runCatching { return searchGoogleGeocode(key, q) }
        }
        return searchNominatim(q)
    }

    private fun searchGooglePlaces(key: String, query: String, biasLat: Double, biasLng: Double): List<PlaceResult> {
        val body = JSONObject().apply {
            put("textQuery", query)
            put("languageCode", "zh-CN")
            put("pageSize", 10)
            if (biasLat != 0.0 || biasLng != 0.0) {
                put("locationBias", JSONObject().put(
                    "circle", JSONObject().apply {
                        put("center", JSONObject().put("latitude", biasLat).put("longitude", biasLng))
                        put("radius", 30000.0)
                    }
                ))
            }
        }
        val conn = (URL(PLACES_SEARCH_ENDPOINT).openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            connectTimeout = 10000
            readTimeout = 15000
            doOutput = true
            setRequestProperty("Content-Type", "application/json; charset=UTF-8")
            setRequestProperty("X-Goog-Api-Key", key)
            setRequestProperty("X-Goog-FieldMask", "places.id,places.displayName,places.formattedAddress,places.location")
            setRequestProperty("User-Agent", UA)
        }
        conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
        val code = conn.responseCode
        val raw = readStream(if (code in 200..299) conn.inputStream else conn.errorStream)
        conn.disconnect()
        if (code != 200) throw IllegalStateException("Places HTTP $code")
        val arr = JSONObject(raw).optJSONArray("places") ?: return emptyList()
        val out = ArrayList<PlaceResult>()
        for (i in 0 until arr.length()) {
            val p = arr.optJSONObject(i) ?: continue
            val loc = p.optJSONObject("location") ?: continue
            val lat = loc.optDouble("latitude", Double.NaN)
            val lng = loc.optDouble("longitude", Double.NaN)
            if (lat.isNaN() || lng.isNaN()) continue
            val name = p.optJSONObject("displayName")?.optString("text").orEmpty().ifBlank { p.optString("formattedAddress") }
            out.add(PlaceResult(name, p.optString("formattedAddress"), lat, lng, p.optString("id")))
        }
        return out
    }

    private fun searchGoogleGeocode(key: String, query: String): List<PlaceResult> {
        val enc = URLEncoder.encode(query, "UTF-8")
        val url = "https://maps.googleapis.com/maps/api/geocode/json?address=$enc&language=zh-CN&key=$key"
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            connectTimeout = 10000; readTimeout = 15000; setRequestProperty("User-Agent", UA)
        }
        val code = conn.responseCode
        val raw = readStream(if (code in 200..299) conn.inputStream else conn.errorStream)
        conn.disconnect()
        if (code != 200) return emptyList()
        val arr = JSONObject(raw).optJSONArray("results") ?: return emptyList()
        val out = ArrayList<PlaceResult>()
        for (i in 0 until minOf(arr.length(), 8)) {
            val r = arr.optJSONObject(i) ?: continue
            val loc = r.optJSONObject("geometry")?.optJSONObject("location") ?: continue
            val addr = r.optString("formatted_address")
            out.add(PlaceResult(addr.substringBefore(',').ifBlank { addr }, addr, loc.optDouble("lat"), loc.optDouble("lng"), r.optString("place_id")))
        }
        return out
    }

    private fun searchNominatim(query: String): List<PlaceResult> {
        val enc = URLEncoder.encode(query, "UTF-8")
        val url = "https://nominatim.openstreetmap.org/search?q=$enc&format=json&limit=8&accept-language=zh-CN"
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            connectTimeout = 10000; readTimeout = 15000; setRequestProperty("User-Agent", UA)
        }
        val code = conn.responseCode
        val raw = readStream(if (code in 200..299) conn.inputStream else conn.errorStream)
        conn.disconnect()
        if (code != 200) return emptyList()
        val arr = JSONArray(raw)
        val out = ArrayList<PlaceResult>()
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val lat = o.optString("lat").toDoubleOrNull() ?: continue
            val lng = o.optString("lon").toDoubleOrNull() ?: continue
            val disp = o.optString("display_name")
            out.add(PlaceResult(o.optString("name").ifBlank { disp.substringBefore(',') }, disp, lat, lng))
        }
        return out
    }

    // ================= 4. Google Static Maps 栅格底图预览（免 Play 服务依赖） =================

    fun fetchStaticMapBitmap(
        ctx: Context,
        centerLat: Double,
        centerLng: Double,
        zoom: Int,
        sizePx: Int = 640,
        satellite: Boolean = false,
        semanticColors: Boolean = false,
        minimalRoads: Boolean = false
    ): Bitmap? {
        val key = Keys.google(ctx)
        if (key.isEmpty()) return null
        val s = sizePx.coerceIn(256, 640)
        val mapType = if (satellite) "satellite" else "roadmap"
        val styles = when {
            satellite -> ""
            minimalRoads -> "&style=element:labels%7Cvisibility:off" +
                "&style=feature:poi%7Cvisibility:off" +
                "&style=feature:transit%7Cvisibility:off" +
                "&style=feature:landscape%7Celement:geometry%7Ccolor:0x101010" +
                "&style=feature:water%7Celement:geometry%7Ccolor:0x101010" +
                "&style=feature:road%7Celement:geometry%7Ccolor:0xffffff" +
                "&style=feature:road%7Celement:geometry.stroke%7Ccolor:0xffffff"
            semanticColors -> "&style=element:labels%7Cvisibility:off" +
                "&style=feature:poi%7Cvisibility:off" +
                "&style=feature:transit%7Cvisibility:off" +
                "&style=feature:landscape%7Celement:geometry%7Ccolor:0xdedede" +
                "&style=feature:landscape.natural%7Celement:geometry%7Ccolor:0x36c25b" +
                "&style=feature:poi.park%7Celement:geometry%7Ccolor:0x36c25b" +
                "&style=feature:water%7Celement:geometry%7Ccolor:0x2b7fff" +
                "&style=feature:road%7Celement:geometry%7Ccolor:0xffffff" +
                "&style=feature:road%7Celement:geometry.stroke%7Ccolor:0xf8f8f8"
            else -> "&style=element:labels%7Cvisibility:off&style=feature:poi%7Cvisibility:off"
        }
        val url = "$STATIC_MAPS_ENDPOINT?center=$centerLat,$centerLng&zoom=${zoom.coerceIn(1, 20)}&size=${s}x${s}&scale=2&maptype=$mapType$styles&key=$key"
        return runCatching {
            val conn = (URL(url).openConnection() as HttpURLConnection).apply {
                connectTimeout = 10000; readTimeout = 15000; setRequestProperty("User-Agent", UA)
            }
            if (conn.responseCode == 200) {
                conn.inputStream.use { BitmapFactory.decodeStream(it) }
            } else null
        }.getOrNull()
    }

    /**
     * v38：生成圆屏 BLE 标准 1200×1200 / 2000mm/px 栅格包（移植自 iOS 221 OverseasRaster，纯 WGS-84 Google Static Maps）。
     * - style == 0（原版）：16 色自携带调色板（flag = 2000 | 0x8000）
     * - style == 5（极简黑白）：2 类语义（0背景/1道路）
     * - 其他（罪恶都市等）：4 类语义（0街区/1道路/2绿地/3水系）
     */
    fun fetchStaticRasterPacket(
        ctx: Context,
        f: MapGeo.Frame,
        cx: Double,
        cy: Double,
        style: Int,
        halfMeters: Double = 1200.0
    ): ByteArray? {
        val cLat = f.lat(cy)
        val cLng = f.lng(cx)
        val zoom = zoomForMeters(cLat, halfMeters * 2.0, 640)
        val isSat = (style == 10)
        val rawBmp = fetchStaticMapBitmap(
            ctx = ctx,
            centerLat = cLat,
            centerLng = cLng,
            zoom = zoom,
            sizePx = 640,
            satellite = isSat,
            semanticColors = (!isSat && style != 0 && style != 5),
            minimalRoads = (style == 5)
        ) ?: return null
        if (isSat) {
            // v45：海外 Static Maps 卫星图也走与国内一致的 SatelliteRaster K-Means 16 色聚类（400×400 @ 3.5m/px）
            return try {
                val scaled = Bitmap.createScaledBitmap(rawBmp, 400, 400, true)
                val px = IntArray(400 * 400)
                scaled.getPixels(px, 0, 400, 0, 0, 400, 400)
                if (scaled !== rawBmp) scaled.recycle()
                SatelliteRaster.encode(f, cx, cy, halfMeters, px).bytes
            } finally {
                rawBmp.recycle()
            }
        }
        // v44：scale=2 返回 1280×1280 高清像素，双线性缩放到精确 1200×1200，告别锯齿马赛克
        val bmp = if (rawBmp.width != 1200 || rawBmp.height != 1200) {
            Bitmap.createScaledBitmap(rawBmp, 1200, 1200, true).also { if (it !== rawBmp) rawBmp.recycle() }
        } else rawBmp
        return try {
            val n = 1200
            val x0 = (cx - halfMeters).roundToInt()
            val y0 = (cy + halfMeters).roundToInt()
            val srcW = bmp.width
            val srcH = bmp.height
            val srcPx = IntArray(srcW * srcH)
            bmp.getPixels(srcPx, 0, srcW, 0, 0, srcW, srcH)

            // v46 修复：zoom 按 640 逻辑像素计算（scale=2 仅倍增清晰度，覆盖地理宽度仍是 640 逻辑像素！），
            // 之前误乘 srcW(1200) 导致 cropRatio=0.5，把中心 50% 强行拉伸 2 倍变成严重放大锯齿！
            val cosLat = cos(Math.toRadians(cLat)).coerceAtLeast(0.05)
            val totalM = 156543.03392 * cosLat / Math.pow(2.0, zoom.toDouble()) * 640.0
            val cropRatio = ((halfMeters * 2.0) / totalM).coerceIn(0.25, 1.0)
            val startFrac = (1.0 - cropRatio) / 2.0

            val out = ByteArrayOutputStream(64 * 1024)
            fun writeU16(v: Int) { out.write(v and 0xFF); out.write((v ushr 8) and 0xFF) }
            fun writeI32(v: Int) { writeU16(v and 0xFFFF); writeU16((v ushr 16) and 0xFFFF) }

            writeU16(f.id)
            writeI32(x0)
            writeI32(y0)
            writeU16(n)
            writeU16(n)

            if (style == 0 || isSat) {
                writeU16(2000 or 0x8000)
                // 统计前 16 主色 RGB565 调色板
                val counts = HashMap<Int, Int>(256)
                val step = 4
                var sy = 0
                while (sy < srcH) {
                    var sx = 0
                    while (sx < srcW) {
                        val c = srcPx[sy * srcW + sx]
                        val rgb565 = (((c shr 19) and 31) shl 11) or (((c shr 10) and 63) shl 5) or ((c shr 3) and 31)
                        counts[rgb565] = (counts[rgb565] ?: 0) + 1
                        sx += step
                    }
                    sy += step
                }
                val ranked = counts.entries.sortedByDescending { it.value }.map { it.key }.take(16).toMutableList()
                while (ranked.size < 16) ranked.add(ranked.lastOrNull() ?: 0)
                for (p in ranked) writeU16(p)
                val cache = HashMap<Int, Int>(256)
                fun nearestIdx(c: Int): Int {
                    val rgb565 = (((c shr 19) and 31) shl 11) or (((c shr 10) and 63) shl 5) or ((c shr 3) and 31)
                    cache[rgb565]?.let { return it }
                    val r = rgb565 shr 11; val g = (rgb565 shr 5) and 63; val b = rgb565 and 31
                    var bestI = 0; var bestD = Int.MAX_VALUE
                    for (i in 0 until 16) {
                        val p = ranked[i]
                        val dr = r - (p shr 11); val dg = g - ((p shr 5) and 63); val db = b - (p and 31)
                        val d = dr * dr * 4 + dg * dg + db * db * 4
                        if (d < bestD) { bestD = d; bestI = i }
                    }
                    cache[rgb565] = bestI
                    return bestI
                }
                writeRle(out, n, srcW, srcH, startFrac, cropRatio, srcPx) { nearestIdx(it) }
            } else {
                writeU16(2000)
                writeRle(out, n, srcW, srcH, startFrac, cropRatio, srcPx) { c ->
                    val r = (c shr 16) and 0xFF
                    val g = (c shr 8) and 0xFF
                    val b = c and 0xFF
                    if (style == 5) {
                        if (r > 180 && g > 180 && b > 180) 1 else 0
                    } else {
                        when {
                            b > r + 45 && b > g + 15 -> 3       // 水系
                            g > r + 30 && g > b + 20 -> 2       // 绿地
                            r > 235 && g > 235 && b > 235 -> 1  // 道路
                            else -> 0                            // 街区
                        }
                    }
                }
            }
            val bytes = out.toByteArray()
            if (RasterPacket.valid(bytes, f.id, x0, y0)) bytes else null
        } finally {
            bmp.recycle()
        }
    }

    private fun writeRle(
        out: ByteArrayOutputStream,
        n: Int,
        srcW: Int,
        srcH: Int,
        startFrac: Double,
        cropRatio: Double,
        srcPx: IntArray,
        classify: (Int) -> Int
    ) {
        var curCls = -1
        var run = 0
        fun flush() {
            var left = run
            while (left > 0) {
                if (left <= 15) {
                    out.write(((left - 1) shl 4) or (curCls and 0x0F))
                    left = 0
                } else {
                    val take = minOf(left, 271)
                    out.write(0xF0 or (curCls and 0x0F))
                    out.write(take - 16)
                    left -= take
                }
            }
            run = 0
        }
        for (y in 0 until n) {
            val sy = ((startFrac + (y.toDouble() / n) * cropRatio) * srcH).toInt().coerceIn(0, srcH - 1)
            val rowOff = sy * srcW
            for (x in 0 until n) {
                val sx = ((startFrac + (x.toDouble() / n) * cropRatio) * srcW).toInt().coerceIn(0, srcW - 1)
                val cls = classify(srcPx[rowOff + sx])
                if (cls == curCls) {
                    run++
                } else {
                    if (run > 0) flush()
                    curCls = cls
                    run = 1
                }
            }
        }
        if (run > 0) flush()
    }

    /** 根据米跨度估算 Google Static Maps 缩放级别（对齐 iOS 221 OverseasRaster）。 */
    fun zoomForMeters(lat: Double, meters: Double, px: Int): Int {
        val targetMpp = (meters / px.coerceAtLeast(1)).coerceAtLeast(0.1)
        val latRad = Math.toRadians(lat.coerceIn(-85.0, 85.0))
        val z = ln(156543.03392 * cos(latRad).coerceAtLeast(0.05) / targetMpp) / ln(2.0)
        return z.roundToInt().coerceIn(3, 19)
    }

    // ================= 工具方法 =================

    private fun decodePolyline(encoded: String): List<DoubleArray> {
        val poly = ArrayList<DoubleArray>()
        var index = 0
        val len = encoded.length
        var lat = 0
        var lng = 0
        while (index < len) {
            var b: Int
            var shift = 0
            var result = 0
            do {
                if (index >= len) return poly
                b = encoded[index++].code - 63
                result = result or ((b and 0x1f) shl shift)
                shift += 5
            } while (b >= 0x20)
            val dLat = if ((result and 1) != 0) (result shr 1).inv() else (result shr 1)
            lat += dLat

            shift = 0
            result = 0
            do {
                if (index >= len) return poly
                b = encoded[index++].code - 63
                result = result or ((b and 0x1f) shl shift)
                shift += 5
            } while (b >= 0x20)
            val dLng = if ((result and 1) != 0) (result shr 1).inv() else (result shr 1)
            lng += dLng

            poly.add(doubleArrayOf(lat / 1e5, lng / 1e5))
        }
        return poly
    }

    private fun readStream(stream: java.io.InputStream?): String {
        if (stream == null) return ""
        return stream.use {
            val out = ByteArrayOutputStream()
            val buf = ByteArray(4096)
            while (true) {
                val n = it.read(buf)
                if (n <= 0) break
                out.write(buf, 0, n)
            }
            out.toString("UTF-8")
        }
    }
}
