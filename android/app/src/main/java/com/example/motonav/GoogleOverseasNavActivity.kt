package com.example.motonav

import android.annotation.SuppressLint
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.text.TextUtils
import android.view.Choreographer
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.webkit.WebChromeClient
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import androidx.activity.OnBackPressedCallback
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.google.android.gms.maps.CameraUpdateFactory
import com.google.android.gms.maps.GoogleMap
import com.google.android.gms.maps.MapView
import com.google.android.gms.maps.model.BitmapDescriptor
import com.google.android.gms.maps.model.BitmapDescriptorFactory
import com.google.android.gms.maps.model.CameraPosition
import com.google.android.gms.maps.model.LatLng
import com.google.android.gms.maps.model.LatLngBounds
import com.google.android.gms.maps.model.MapStyleOptions
import com.google.android.gms.maps.model.Marker
import com.google.android.gms.maps.model.MarkerOptions
import com.google.android.gms.maps.model.Polyline
import com.google.android.gms.maps.model.PolylineOptions
import org.json.JSONArray
import java.util.Calendar

/**
 * v42：原生 Google Maps SDK for Android 3D 矢量导航页（零高德 SDK）。
 * - 若编译时已通过 GitHub Secret `GOOGLE_MAPS_API_KEY` 注入 Manifest：
 *   自动启用 **真·原生 `com.google.android.gms.maps.MapView`**（60fps OpenGL/Vulkan、3D 建筑、48° 俯仰、车头朝上平滑跟随、实时路况 `TrafficLayer`、夜间深色主题、已走灰线/前方 Google 蓝高亮）。
 * - 若未配置编译期 Secret（公开源码直编）：自动降级为 Google Maps JavaScript API v3（硬件加速 WebView，直接复用 App 内运行时 Key）或清晰暗黑瓦片兜底。
 * - 支持三星 Fold 8 阔折叠内屏展开（不锁竖屏、居中限宽卡片）。
 */
class GoogleOverseasNavActivity : AppCompatActivity() {
    private val S = NavStyle
    private fun dp(v: Int) = S.dpi(this, v)
    private val main = Handler(Looper.getMainLooper())

    private lateinit var root: FrameLayout
    private var nativeMapView: MapView? = null
    private var googleMap: GoogleMap? = null
    private var pastPoly: Polyline? = null
    private var aheadPoly: Polyline? = null
    private val trafficPolys = ArrayList<Polyline>()
    private var navMarker: Marker? = null
    private var smoothLat = Double.NaN
    private var smoothLng = Double.NaN
    private var smoothBearing = 0f
    private var bearingVel = 0f
    private var anchorLat = Double.NaN
    private var anchorLng = Double.NaN
    private var anchorBearing = 0f
    private var anchorSpeedMps = 0.0
    private var anchorAtMs = 0L
    private var anchorOnRoute = false
    private var anchorRouteM = 0.0
    private var lastFrameMs = 0L
    private var routeCumM: DoubleArray = DoubleArray(0)
    private var routeTotalM: Double = 0.0
    private var lastPolyNearIdx = -1
    private var frameActive = false
    private var nativeReady = false
    private var userPanned = false
    private var routeLatLngs: List<LatLng> = emptyList()
    private var routeMeta = GoogleOverseas.RouteMeta()

    private var webView: WebView? = null
    private var webReady = false
    private var useNativeSdk = false

    private lateinit var turnCard: LinearLayout
    private lateinit var arrow: TurnArrowView
    private lateinit var distText: TextView
    private lateinit var roadText: TextView
    private lateinit var statusText: TextView
    private lateinit var speedNum: TextView
    private lateinit var remainText: TextView
    private lateinit var etaText: TextView
    private lateinit var bottomCard: LinearLayout
    private lateinit var viewModeBtn: TextView
    private var pauseBtn: TextView? = null
    private var simSpeedBtn: TextView? = null

    private var followMode = true
    private var lastPushAt = 0L

    private fun hasManifestGoogleKey(): Boolean = runCatching {
        val ai = packageManager.getApplicationInfo(packageName, PackageManager.GET_META_DATA)
        !ai.metaData?.getString("com.google.android.geo.API_KEY").isNullOrBlank()
    }.getOrDefault(false)

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        supportActionBar?.hide()
        val route = GoogleOverseasGuide.route
        if (route == null) { finish(); return }

        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        WindowInsetsControllerCompat(window, window.decorView).apply {
            hide(WindowInsetsCompat.Type.statusBars())
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
        window.navigationBarColor = Color.TRANSPARENT

        root = FrameLayout(this).apply { setBackgroundColor(Color.parseColor("#0F131A")) }
        routeLatLngs = route.points.map { LatLng(it[0], it[1]) }
        buildRouteCum(routeLatLngs)
        routeMeta = GoogleOverseas.metaFor(route.key)
        useNativeSdk = hasManifestGoogleKey()

        if (useNativeSdk) {
            val mv = MapView(this)
            nativeMapView = mv
            root.addView(mv, FrameLayout.LayoutParams(-1, -1))
            mv.onCreate(savedInstanceState)
            mv.getMapAsync { gm ->
                googleMap = gm
                setupNativeMap(gm)
            }
        } else {
            val wv = WebView(this).apply {
                setLayerType(View.LAYER_TYPE_HARDWARE, null)
                setBackgroundColor(Color.parseColor("#0F131A"))
                settings.apply {
                    javaScriptEnabled = true
                    domStorageEnabled = true
                    cacheMode = WebSettings.LOAD_DEFAULT
                    mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
                }
                webChromeClient = WebChromeClient()
                webViewClient = object : WebViewClient() {
                    override fun onPageFinished(view: WebView?, url: String?) { webReady = true }
                }
            }
            webView = wv
            root.addView(wv, FrameLayout.LayoutParams(-1, -1))
            val routeJson = buildRouteJson(route)
            val gKey = Keys.google(this)
            val html = if (gKey.isNotEmpty()) buildGoogleMapsHtml(gKey, routeJson) else buildOsmFallbackHtml(routeJson)
            wv.loadDataWithBaseURL("https://maps.googleapis.com/", html, "text/html", "UTF-8", null)
        }

        buildTurnCard()
        buildSpeedBadge()
        buildBottomCard()
        setContentView(root)

        ViewCompat.setOnApplyWindowInsetsListener(root) { _, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            (turnCard.layoutParams as FrameLayout.LayoutParams).apply {
                leftMargin = bars.left + dp(12); rightMargin = bars.right + dp(12); topMargin = bars.top + dp(10)
            }
            (bottomCard.layoutParams as FrameLayout.LayoutParams).apply {
                leftMargin = bars.left + dp(12); rightMargin = bars.right + dp(12); bottomMargin = bars.bottom + dp(10)
            }
            turnCard.requestLayout(); bottomCard.requestLayout()
            insets
        }
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() { finish() }
        })
        main.post(refresh)
    }

    private fun createNavPuckIcon(): BitmapDescriptor {
        val sz = dp(40)
        val bmp = android.graphics.Bitmap.createBitmap(sz, sz, android.graphics.Bitmap.Config.ARGB_8888)
        val c = android.graphics.Canvas(bmp)
        val cx = sz / 2f; val cy = sz / 2f
        val halo = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor("#444285F4") }
        val white = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
        val blue = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor("#4285F4") }
        c.drawCircle(cx, cy, sz * 0.48f, halo)
        c.drawCircle(cx, cy, sz * 0.34f, white)
        c.drawCircle(cx, cy, sz * 0.28f, blue)
        val tri = android.graphics.Path().apply {
            moveTo(cx, cy - sz * 0.19f)
            lineTo(cx + sz * 0.15f, cy + sz * 0.14f)
            lineTo(cx, cy + sz * 0.06f)
            lineTo(cx - sz * 0.15f, cy + sz * 0.14f)
            close()
        }
        c.drawPath(tri, white)
        return BitmapDescriptorFactory.fromBitmap(bmp)
    }

    private fun shortestDelta(from: Float, to: Float): Float {
        var d = (to - from) % 360f
        if (d > 180f) d -= 360f
        if (d < -180f) d += 360f
        return d
    }

    private fun drawNativeTrafficOverlays(gm: GoogleMap) {
        trafficPolys.forEach { it.remove() }
        trafficPolys.clear()
        for (iv in routeMeta.trafficIntervals) {
            if (iv.startIdx in routeLatLngs.indices && iv.endIdx in routeLatLngs.indices && iv.endIdx > iv.startIdx) {
                val color = if (iv.status == 3) Color.parseColor("#EA4335") else Color.parseColor("#FBBC04")
                trafficPolys.add(gm.addPolyline(
                    PolylineOptions()
                        .addAll(routeLatLngs.subList(iv.startIdx, iv.endIdx + 1))
                        .color(color)
                        .width(dp(9).toFloat())
                        .zIndex(4f)
                ))
            }
        }
    }

    private fun setupNativeMap(gm: GoogleMap) {
        gm.mapType = GoogleMap.MAP_TYPE_NORMAL
        gm.isBuildingsEnabled = true
        gm.isTrafficEnabled = true
        gm.isIndoorEnabled = false
        gm.uiSettings.apply {
            isCompassEnabled = false
            isMyLocationButtonEnabled = false
            isZoomControlsEnabled = false
            isTiltGesturesEnabled = true
            isRotateGesturesEnabled = true
        }
        runCatching { gm.setMapStyle(MapStyleOptions(DARK_MAP_STYLE)) }
        gm.setOnCameraMoveStartedListener { reason ->
            if (reason == GoogleMap.OnCameraMoveStartedListener.REASON_GESTURE) {
                userPanned = true
                followMode = false
                viewModeBtn.text = "跟随"
            }
        }
        if (routeLatLngs.isNotEmpty()) {
            pastPoly = gm.addPolyline(
                PolylineOptions().color(Color.parseColor("#5C6B82")).width(dp(6).toFloat()).zIndex(2f)
            )
            aheadPoly = gm.addPolyline(
                PolylineOptions().addAll(routeLatLngs).color(Color.parseColor("#4285F4")).width(dp(9).toFloat()).zIndex(3f)
            )
            drawNativeTrafficOverlays(gm)
            gm.addMarker(MarkerOptions().position(routeLatLngs.last()).title("终点"))
            val start = routeLatLngs.first()
            smoothLat = start.latitude; smoothLng = start.longitude; smoothBearing = GoogleOverseasGuide.bearing
            navMarker = gm.addMarker(
                MarkerOptions()
                    .position(start)
                    .icon(createNavPuckIcon())
                    .anchor(0.5f, 0.5f)
                    .flat(true)
                    .rotation(smoothBearing)
                    .zIndex(10f)
            )
            gm.moveCamera(CameraUpdateFactory.newCameraPosition(
                CameraPosition.Builder().target(start).zoom(18.0f).tilt(48f).bearing(smoothBearing).build()
            ))
        }
        nativeReady = true
    }

    private fun fitNativeOverview() {
        val gm = googleMap ?: return
        if (routeLatLngs.size < 2) return
        val b = LatLngBounds.Builder()
        routeLatLngs.forEach { b.include(it) }
        gm.animateCamera(CameraUpdateFactory.newLatLngBounds(b.build(), dp(96)), 500, null)
    }

    override fun onStart() { super.onStart(); nativeMapView?.onStart() }
    override fun onResume() {
        super.onResume()
        nativeMapView?.onResume()
        if (useNativeSdk && !frameActive) {
            frameActive = true
            lastFrameMs = SystemClock.elapsedRealtime()
            Choreographer.getInstance().postFrameCallback(frameCallback)
        }
    }
    override fun onPause() {
        frameActive = false
        Choreographer.getInstance().removeFrameCallback(frameCallback)
        nativeMapView?.onPause()
        super.onPause()
    }
    override fun onStop() { nativeMapView?.onStop(); super.onStop() }
    override fun onLowMemory() { super.onLowMemory(); nativeMapView?.onLowMemory() }
    override fun onSaveInstanceState(outState: Bundle) { super.onSaveInstanceState(outState); nativeMapView?.onSaveInstanceState(outState) }
    override fun onDestroy() {
        frameActive = false
        Choreographer.getInstance().removeFrameCallback(frameCallback)
        main.removeCallbacks(refresh)
        nativeMapView?.onDestroy()
        runCatching { webView?.destroy() }
        super.onDestroy()
    }

    private fun buildRouteCum(pts: List<LatLng>) {
        val cum = DoubleArray(pts.size)
        var acc = 0.0
        for (i in 1 until pts.size) {
            val a = pts[i - 1]; val b = pts[i]
            val cosLat = kotlin.math.cos(Math.toRadians((a.latitude + b.latitude) * 0.5)).coerceAtLeast(0.2)
            val dx = (b.longitude - a.longitude) * 111320.0 * cosLat
            val dy = (b.latitude - a.latitude) * 110574.0
            acc += kotlin.math.hypot(dx, dy)
            cum[i] = acc
        }
        routeCumM = cum
        routeTotalM = acc
        lastPolyNearIdx = -1
    }

    private fun pointAlongRoute(distM: Double): LatLng? {
        val pts = routeLatLngs; val cum = routeCumM
        if (pts.size < 2 || cum.size != pts.size) return null
        val d = distM.coerceIn(0.0, routeTotalM)
        var lo = 0; var hi = pts.size - 2
        while (lo < hi) {
            val mid = (lo + hi + 1) ushr 1
            if (cum[mid] <= d) lo = mid else hi = mid - 1
        }
        val segLen = (cum[lo + 1] - cum[lo]).coerceAtLeast(1e-4)
        val t = ((d - cum[lo]) / segLen).coerceIn(0.0, 1.0)
        val a = pts[lo]; val b = pts[lo + 1]
        return LatLng(a.latitude + (b.latitude - a.latitude) * t, a.longitude + (b.longitude - a.longitude) * t)
    }

    private fun projectOnRoute(lat: Double, lng: Double): Triple<Double, Double, Int> {
        val pts = routeLatLngs; val cum = routeCumM
        if (pts.size < 2 || cum.size != pts.size) return Triple(0.0, Double.MAX_VALUE, 0)
        val cosLat = kotlin.math.cos(Math.toRadians(lat)).coerceAtLeast(0.2)
        var bestDistSq = Double.MAX_VALUE; var bestM = 0.0
        var bestIdx = lastPolyNearIdx.coerceIn(0, pts.size - 2)
        fun scan(s: Int, e: Int) {
            for (i in s..e) {
                val a = pts[i]; val b = pts[i + 1]
                val ax = (a.longitude - lng) * 111320.0 * cosLat
                val ay = (a.latitude - lat) * 110574.0
                val bx = (b.longitude - lng) * 111320.0 * cosLat
                val by = (b.latitude - lat) * 110574.0
                val vx = bx - ax; val vy = by - ay
                val lenSq = vx * vx + vy * vy
                val t = if (lenSq > 0.01) ((-ax * vx - ay * vy) / lenSq).coerceIn(0.0, 1.0) else 0.0
                val px = ax + vx * t; val py = ay + vy * t
                val dSq = px * px + py * py
                if (dSq < bestDistSq) { bestDistSq = dSq; bestM = cum[i] + (cum[i + 1] - cum[i]) * t; bestIdx = i }
            }
        }
        scan((bestIdx - 25).coerceAtLeast(0), (bestIdx + 100).coerceAtMost(pts.size - 2))
        if (bestDistSq > 45.0 * 45.0) scan(0, pts.size - 2)
        return Triple(bestM, bestDistSq, bestIdx)
    }

    // v46：Vsync 60fps Choreographer 驱动 + 沿路线速度外推 + 临界阻尼航向，彻底告别 200ms 阶梯顿挫感
    private val frameCallback = object : Choreographer.FrameCallback {
        override fun doFrame(frameTimeNanos: Long) {
            if (!frameActive) return
            val gm = googleMap
            if (nativeReady && gm != null && !anchorLat.isNaN() && !anchorLng.isNaN()) {
                val now = SystemClock.elapsedRealtime()
                val dt = ((now - lastFrameMs) / 1000.0).coerceIn(0.004, 0.08)
                lastFrameMs = now
                val elapsed = ((now - anchorAtMs) / 1000.0).coerceIn(0.0, 1.5)
                val targetLat: Double
                val targetLng: Double
                if (anchorOnRoute && anchorSpeedMps > 0.4) {
                    val ext = pointAlongRoute(anchorRouteM + anchorSpeedMps * elapsed)
                    if (ext != null) { targetLat = ext.latitude; targetLng = ext.longitude }
                    else { targetLat = anchorLat; targetLng = anchorLng }
                } else if (anchorSpeedMps > 0.4) {
                    val rad = Math.toRadians(anchorBearing.toDouble())
                    val cosLat = kotlin.math.cos(Math.toRadians(anchorLat)).coerceAtLeast(0.2)
                    targetLat = anchorLat + (anchorSpeedMps * elapsed * kotlin.math.cos(rad)) / 110574.0
                    targetLng = anchorLng + (anchorSpeedMps * elapsed * kotlin.math.sin(rad)) / (111320.0 * cosLat)
                } else {
                    targetLat = anchorLat; targetLng = anchorLng
                }
                if (smoothLat.isNaN()) {
                    smoothLat = targetLat; smoothLng = targetLng; smoothBearing = anchorBearing; bearingVel = 0f
                } else {
                    val alpha = 1.0 - kotlin.math.exp(-dt / 0.10)
                    smoothLat += (targetLat - smoothLat) * alpha
                    smoothLng += (targetLng - smoothLng) * alpha
                    val omega = 8.0f
                    val dBrg = shortestDelta(smoothBearing, anchorBearing)
                    val acc = omega * omega * dBrg - 2f * omega * bearingVel
                    bearingVel += acc * dt.toFloat()
                    smoothBearing = (smoothBearing + bearingVel * dt.toFloat() + 360f) % 360f
                }
                val cur = LatLng(smoothLat, smoothLng)
                navMarker?.position = cur
                navMarker?.rotation = smoothBearing
                if (followMode && !userPanned) {
                    gm.moveCamera(CameraUpdateFactory.newCameraPosition(
                        CameraPosition.Builder().target(cur).zoom(18.1f).tilt(48f).bearing(smoothBearing).build()
                    ))
                }
            }
            Choreographer.getInstance().postFrameCallback(this)
        }
    }

    private fun buildRouteJson(route: WebMotorRoute): String {
        val arr = JSONArray()
        for (p in route.points) arr.put(JSONArray().put(p[0]).put(p[1]))
        return arr.toString()
    }

    private fun buildGoogleMapsHtml(apiKey: String, routeJson: String): String {
        val safeKey = apiKey.replace("\"", "").replace("'", "")
        return """
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"/>
<style>
  html, body { margin:0; padding:0; width:100%; height:100%; overflow:hidden; background:#0f131a; }
  #rotWrap { position:absolute; left:50%; top:50%; width:180vmax; height:180vmax; margin-left:-90vmax; margin-top:-90vmax; transition:transform 0.25s linear; transform-origin:50% 50%; will-change:transform; }
  #map { width:100%; height:100%; }
  #puck { position:fixed; left:50%; top:66%; width:48px; height:48px; margin-left:-24px; margin-top:-24px; pointer-events:none; z-index:20; transition:opacity 0.2s; }
</style>
</head>
<body>
<div id="rotWrap"><div id="map"></div></div>
<svg id="puck" viewBox="0 0 64 64">
  <circle cx="32" cy="32" r="26" fill="rgba(66,133,244,0.26)"/>
  <circle cx="32" cy="32" r="16" fill="#ffffff"/>
  <circle cx="32" cy="32" r="13" fill="#4285F4"/>
  <polygon points="32,20 40,39 32,35 24,39" fill="#ffffff"/>
</svg>
<script>
const ROUTE = $routeJson;
let map, aheadLine, pastLine, trafficLayer, ready = false;
function initMap() {
  const start = ROUTE.length ? {lat: ROUTE[0][0], lng: ROUTE[0][1]} : {lat:35.6812, lng:139.7671};
  map = new google.maps.Map(document.getElementById('map'), {
    center: start, zoom: 18, disableDefaultUI: true, gestureHandling: 'greedy', mapTypeId: 'roadmap',
    styles: $DARK_MAP_STYLE
  });
  trafficLayer = new google.maps.TrafficLayer();
  trafficLayer.setMap(map);
  const path = ROUTE.map(p => ({lat: p[0], lng: p[1]}));
  pastLine = new google.maps.Polyline({ path: [], strokeColor: '#5c6b82', strokeOpacity: 0.85, strokeWeight: 7, map: map, zIndex: 2 });
  aheadLine = new google.maps.Polyline({ path: path, strokeColor: '#4285F4', strokeOpacity: 1.0, strokeWeight: 9, map: map, zIndex: 3 });
  if (path.length) new google.maps.Marker({ position: path[path.length - 1], map: map, title: '终点' });
  ready = true;
}
window.updateNav = function(lat, lng, bearing, isFollow) {
  if (!ready || !map) return;
  const wrap = document.getElementById('rotWrap'), puck = document.getElementById('puck');
  let nearIdx = 0, bestD = 1e18;
  for (let i = 0; i < ROUTE.length; i++) {
    const dl = ROUTE[i][0] - lat, dn = ROUTE[i][1] - lng, d = dl*dl + dn*dn;
    if (d < bestD) { bestD = d; nearIdx = i; }
  }
  pastLine.setPath(ROUTE.slice(0, nearIdx + 1).map(p => ({lat: p[0], lng: p[1]})));
  aheadLine.setPath([{lat: lat, lng: lng}].concat(ROUTE.slice(nearIdx).map(p => ({lat: p[0], lng: p[1]}))));
  if (isFollow) {
    wrap.style.transform = 'rotate(' + (-bearing).toFixed(1) + 'deg)';
    puck.style.opacity = '1';
    const rad = bearing * Math.PI / 180, cosLat = Math.max(0.05, Math.cos(lat * Math.PI / 180));
    if (map.getZoom() !== 18) map.setZoom(18);
    map.panTo({lat: lat + (90*Math.cos(rad))/111320, lng: lng + (90*Math.sin(rad))/(111320*cosLat)});
  } else {
    wrap.style.transform = 'rotate(0deg)'; puck.style.opacity = '0.35';
  }
};
window.fitOverview = function() {
  if (!ready || !map || !ROUTE.length) return;
  const bounds = new google.maps.LatLngBounds();
  ROUTE.forEach(p => bounds.extend({lat: p[0], lng: p[1]}));
  document.getElementById('rotWrap').style.transform = 'rotate(0deg)';
  map.fitBounds(bounds, 120);
};
</script>
<script async defer src="https://maps.googleapis.com/maps/api/js?key=$safeKey&language=zh-CN&callback=initMap"></script>
</body>
</html>
""".trimIndent()
    }

    private fun buildOsmFallbackHtml(routeJson: String): String = """
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"/>
<link rel="stylesheet" href="https://unpkg.com/leaflet@1.9.4/dist/leaflet.css"/>
<script src="https://unpkg.com/leaflet@1.9.4/dist/leaflet.js"></script>
<style>
  html, body { margin:0; padding:0; width:100%; height:100%; overflow:hidden; background:#0f131a; }
  #rotWrap { position:absolute; left:50%; top:50%; width:180vmax; height:180vmax; margin-left:-90vmax; margin-top:-90vmax; transition:transform 0.25s linear; transform-origin:50% 50%; }
  #map { width:100%; height:100%; }
  #puck { position:fixed; left:50%; top:66%; width:48px; height:48px; margin-left:-24px; margin-top:-24px; pointer-events:none; z-index:999; }
</style>
</head>
<body>
<div id="rotWrap"><div id="map"></div></div>
<svg id="puck" viewBox="0 0 64 64">
  <circle cx="32" cy="32" r="26" fill="rgba(66,133,244,0.26)"/>
  <circle cx="32" cy="32" r="16" fill="#ffffff"/>
  <circle cx="32" cy="32" r="13" fill="#4285F4"/>
  <polygon points="32,20 40,39 32,35 24,39" fill="#ffffff"/>
</svg>
<script>
const ROUTE = $routeJson;
const start = ROUTE.length ? ROUTE[0] : [35.6812, 139.7671];
const map = L.map('map', { zoomControl:false, attributionControl:false }).setView(start, 18);
L.tileLayer('https://{s}.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}{r}.png', { maxZoom: 20 }).addTo(map);
const pastLine = L.polyline([], { color:'#5c6b82', weight:7, opacity:0.85 }).addTo(map);
const aheadLine = L.polyline(ROUTE, { color:'#4285F4', weight:9, opacity:1 }).addTo(map);
if (ROUTE.length) L.circleMarker(ROUTE[ROUTE.length-1], { radius:8, color:'#fff', weight:2, fillColor:'#EA4335', fillOpacity:1 }).addTo(map);
window.updateNav = function(lat, lng, bearing, isFollow) {
  const wrap = document.getElementById('rotWrap'), puck = document.getElementById('puck');
  let nearIdx = 0, bestD = 1e18;
  for (let i = 0; i < ROUTE.length; i++) {
    const dl = ROUTE[i][0] - lat, dn = ROUTE[i][1] - lng, d = dl*dl + dn*dn;
    if (d < bestD) { bestD = d; nearIdx = i; }
  }
  pastLine.setLatLngs(ROUTE.slice(0, nearIdx + 1));
  aheadLine.setLatLngs([[lat, lng]].concat(ROUTE.slice(nearIdx)));
  if (isFollow) {
    wrap.style.transform = 'rotate(' + (-bearing).toFixed(1) + 'deg)'; puck.style.opacity = '1';
    const rad = bearing * Math.PI / 180, cosLat = Math.max(0.05, Math.cos(lat * Math.PI / 180));
    map.setView([lat + (90*Math.cos(rad))/111320, lng + (90*Math.sin(rad))/(111320*cosLat)], 18, { animate:true });
  } else {
    wrap.style.transform = 'rotate(0deg)'; puck.style.opacity = '0.35';
  }
};
window.fitOverview = function() {
  document.getElementById('rotWrap').style.transform = 'rotate(0deg)';
  if (ROUTE.length) map.fitBounds(L.latLngBounds(ROUTE), { padding:[80,80] });
};
</script>
</body>
</html>
""".trimIndent()

    private fun label(size: Float, color: Int = S.TEXT, bold: Boolean = false) = TextView(this).apply {
        textSize = size; setTextColor(color); includeFontPadding = false; typeface = if (bold) S.BOLD else S.MEDIUM
    }

    private fun buildTurnCard() {
        turnCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = S.round(this@GoogleOverseasNavActivity, Color.parseColor("#0B6E4F"), 20f, Color.parseColor("#1D8E6B"))
            elevation = S.dp(this@GoogleOverseasNavActivity, 10f)
            setPadding(dp(12), dp(12), dp(14), dp(10))
        }
        val row = LinearLayout(this).apply { gravity = Gravity.CENTER_VERTICAL }
        val arrowBox = FrameLayout(this).apply { background = S.round(this@GoogleOverseasNavActivity, Color.parseColor("#094E38"), 16f) }
        arrow = TurnArrowView(this)
        arrowBox.addView(arrow, FrameLayout.LayoutParams(-1, -1).apply { setMargins(dp(7), dp(7), dp(7), dp(7)) })
        row.addView(arrowBox, LinearLayout.LayoutParams(dp(64), dp(64)))
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(14), 0, 0, 0) }
        distText = label(34f, Color.WHITE, bold = true).apply { typeface = S.NUM; isSingleLine = true }
        roadText = label(16f, Color.parseColor("#E6FFF6")).apply { maxLines = 2; ellipsize = TextUtils.TruncateAt.END }
        col.addView(distText); col.addView(roadText)
        row.addView(col, LinearLayout.LayoutParams(0, -2, 1f))
        turnCard.addView(row)
        statusText = label(11.5f, Color.parseColor("#B6E8D7")).apply {
            isSingleLine = true; ellipsize = TextUtils.TruncateAt.END; setPadding(dp(2), dp(7), 0, 0)
        }
        turnCard.addView(statusText)
        root.addView(turnCard, FrameLayout.LayoutParams(-1, -2, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
    }

    private fun buildSpeedBadge() {
        val badge = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER
            background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(Color.parseColor("#E6141A24")); setStroke(dp(2), Color.parseColor("#4285F4")) }
            elevation = S.dp(this@GoogleOverseasNavActivity, 8f)
        }
        speedNum = label(24f, Color.WHITE, bold = true).apply { typeface = S.NUM; gravity = Gravity.CENTER; text = "--" }
        badge.addView(speedNum)
        badge.addView(label(9f, Color.parseColor("#A5B4C8")).apply { text = "km/h"; gravity = Gravity.CENTER })
        root.addView(badge, FrameLayout.LayoutParams(dp(64), dp(64), Gravity.START or Gravity.BOTTOM).apply {
            leftMargin = dp(14); bottomMargin = dp(96)
        })
    }

    private fun buildBottomCard() {
        bottomCard = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            background = S.round(this@GoogleOverseasNavActivity, Color.parseColor("#F0141A24"), 22f, Color.parseColor("#2A3547"))
            elevation = S.dp(this@GoogleOverseasNavActivity, 10f)
            setPadding(dp(16), dp(12), dp(12), dp(12))
        }
        val info = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        remainText = label(20f, Color.WHITE, bold = true).apply { typeface = S.NUM }
        etaText = label(12f, Color.parseColor("#9BA8BD"))
        info.addView(remainText); info.addView(etaText)
        bottomCard.addView(info, LinearLayout.LayoutParams(0, -2, 1f))

        bottomCard.addView(chipBtn("主页", Color.parseColor("#232F42")) {
            // 返回主界面（保持导航在后台继续运行，方便查看/复制调试信息或切设置）
            finish()
        }, LinearLayout.LayoutParams(-2, dp(40)).apply { rightMargin = dp(6) })

        viewModeBtn = chipBtn("全览", Color.parseColor("#232F42")) {
            followMode = !followMode
            userPanned = false
            viewModeBtn.text = if (followMode) "全览" else "跟随"
            if (!followMode) {
                if (useNativeSdk) fitNativeOverview()
                else if (webReady) webView?.evaluateJavascript("if(window.fitOverview) window.fitOverview();", null)
            }
        }
        bottomCard.addView(viewModeBtn, LinearLayout.LayoutParams(-2, dp(40)).apply { rightMargin = dp(6) })

        if (GoogleOverseasGuide.simulation) {
            pauseBtn = chipBtn("暂停", Color.parseColor("#232F42")) {
                GoogleOverseasGuide.togglePause()
                pauseBtn?.text = if (GoogleOverseasGuide.paused) "继续" else "暂停"
            }
            bottomCard.addView(pauseBtn, LinearLayout.LayoutParams(-2, dp(40)).apply { rightMargin = dp(8) })
            simSpeedBtn = chipBtn("${GoogleOverseasGuide.simulationKmh}", Color.parseColor("#232F42")) {
                GoogleOverseasGuide.cycleSimSpeed()
                simSpeedBtn?.text = "${GoogleOverseasGuide.simulationKmh}"
            }
            bottomCard.addView(simSpeedBtn, LinearLayout.LayoutParams(-2, dp(40)).apply { rightMargin = dp(8) })
        }
        bottomCard.addView(chipBtn("结束", Color.parseColor("#D93025")) {
            GoogleOverseasGuide.stop(true)
            finish()
        }.apply { setTextColor(Color.WHITE) }, LinearLayout.LayoutParams(-2, dp(40)))
        root.addView(bottomCard, FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL))
    }

    private fun chipBtn(t: String, bg: Int, onClick: () -> Unit) = TextView(this).apply {
        text = t; textSize = 13f; typeface = S.BOLD; setTextColor(Color.WHITE); gravity = Gravity.CENTER
        setPadding(dp(12), 0, dp(12), 0)
        background = S.round(this@GoogleOverseasNavActivity, bg, 14f)
        setOnClickListener { onClick() }
    }

    private val refresh = object : Runnable {
        override fun run() {
            val g = GoogleOverseasGuide
            if (!g.active && !g.arrived) { finish(); return }
            arrow.dir = g.direction
            distText.text = if (g.turnMeters >= 1000) "%.1f 公里".format(g.turnMeters / 1000.0) else "${g.turnMeters} 米"
            roadText.text = g.instruction
            val engineTag = if (useNativeSdk) "原生3D" else if (Keys.hasGoogle(this@GoogleOverseasNavActivity)) "JS高清" else "暗黑瓦片"
            val metaTag = buildString {
                if (routeMeta.tollText.isNotEmpty()) append(" · 过路费约 ${routeMeta.tollText}")
                if (routeMeta.trafficIntervals.isNotEmpty()) append(" · 拥堵${routeMeta.trafficIntervals.size}段")
            }
            statusText.text = "${g.status} · $engineTag$metaTag · 圆屏: ${BleLink.status}"
            speedNum.text = if (g.lat.isNaN()) "--" else "${g.speed}"
            remainText.text = if (g.remaining >= 1000) "%.1f km".format(g.remaining / 1000.0) else "${g.remaining} m"
            val cal = Calendar.getInstance().apply { add(Calendar.SECOND, g.remainingS) }
            etaText.text = "预计 %02d:%02d · %d 分钟".format(cal.get(Calendar.HOUR_OF_DAY), cal.get(Calendar.MINUTE), (g.remainingS / 60).coerceAtLeast(1))

            if (!g.lat.isNaN() && !g.lng.isNaN()) {
                val nowEl = SystemClock.elapsedRealtime()
                val posChanged = anchorLat != g.lat || anchorLng != g.lng || anchorBearing != g.bearing
                if (posChanged || anchorLat.isNaN()) {
                    anchorLat = g.lat
                    anchorLng = g.lng
                    anchorBearing = g.bearing
                    anchorSpeedMps = if (g.paused) 0.0 else g.speed / 3.6
                    anchorAtMs = nowEl
                    if (routeTotalM > 10.0) {
                        val (projM, distSq, nearIdx) = projectOnRoute(g.lat, g.lng)
                        anchorRouteM = projM
                        anchorOnRoute = distSq <= 28.0 * 28.0
                        if (useNativeSdk && nativeReady && nearIdx != lastPolyNearIdx && nowEl - lastPushAt >= 800L) {
                            lastPushAt = nowEl
                            lastPolyNearIdx = nearIdx
                            pastPoly?.points = routeLatLngs.subList(0, nearIdx + 1)
                            val ahead = ArrayList<LatLng>(routeLatLngs.size - nearIdx + 1)
                            ahead.add(LatLng(g.lat, g.lng))
                            ahead.addAll(routeLatLngs.subList(nearIdx, routeLatLngs.size))
                            aheadPoly?.points = ahead
                        }
                    } else {
                        anchorOnRoute = false
                    }
                }
                if (!useNativeSdk && webReady && nowEl - lastPushAt >= 200L) {
                    lastPushAt = nowEl
                    webView?.evaluateJavascript("if(window.updateNav) window.updateNav(${g.lat}, ${g.lng}, ${g.bearing}, $followMode);", null)
                }
            }
            main.postDelayed(this, 200)
        }
    }

    companion object {
        private const val DARK_MAP_STYLE = """[
          {"elementType":"geometry","stylers":[{"color":"#1d2430"}]},
          {"elementType":"labels.text.stroke","stylers":[{"color":"#1d2430"}]},
          {"elementType":"labels.text.fill","stylers":[{"color":"#9aa7bd"}]},
          {"featureType":"poi","elementType":"labels.text.fill","stylers":[{"color":"#7b8aa1"}]},
          {"featureType":"road","elementType":"geometry","stylers":[{"color":"#333e50"}]},
          {"featureType":"road.arterial","elementType":"geometry","stylers":[{"color":"#3d4c63"}]},
          {"featureType":"road.highway","elementType":"geometry","stylers":[{"color":"#4f6485"}]},
          {"featureType":"water","elementType":"geometry","stylers":[{"color":"#10253a"}]},
          {"featureType":"landscape.natural","elementType":"geometry","stylers":[{"color":"#1a2f2a"}]},
          {"featureType":"poi.park","elementType":"geometry","stylers":[{"color":"#1d3a30"}]}
        ]"""
    }
}
