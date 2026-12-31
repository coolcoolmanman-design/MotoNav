import Foundation
import ObjectiveC
import CoreLocation
import UIKit
import WatchConnectivity
import UserNotifications

/// 版本：跟随 App 版本（见 Config.swift）
///
/// 高德导航 ↔ 圆屏：
/// - 规划路线、开始 / 停止导航（实时 GPS 或模拟）
/// - 高德每秒给一次导航信息：转向图标、到路口的距离、路名、剩余里程和时间 → 按安卓版同样的格式发给圆屏
/// - 两次导航信息之间按车速推算距离（每 0.2 秒），圆屏上的数字和进度环走得更顺
/// - 车速、电子眼限速、播报文字（交给 Speech 念，播报时压低音乐）
/// - iOS v0.2 和安卓版对齐：
///   · 路口实际转弯角度 "L,153,-128"（第三个数：负数向左、正数向右），按路线形状算
///   · 车道 "#j,…"；前方红绿灯距离 "#g,米"（300 米内）
///   · 测速牌按车速提前提醒（500~1000 米），按位置跟踪到经过为止；前方 1 公里电子眼画在小地图上 "#c,…"
///   · 小地图：位置 "#p"、路线和路上红绿灯（MapFeeder）、路况颜色 "#u"
///   · GPS 信号弱 "#x"、更快路线 "#h"（导航画面上可以一键切换）、拥堵重算也显示“重新规划中”
/// - iOS v0.3：
///   · 一次规划最多 3 条路线（躲避拥堵），可选“不走高速”，界面上对比后选一条
///   · 按导入的高德分享路线规划（沿路挑途经点，见 AmapShare.swift），偏航后按原路线回去（ShareGuide）
///   · 巡航模式（不设目的地）：高德“智能巡航”提醒电子眼和道路安全设施，"#z,1/0"，小地图照常显示
/// - iOS v0.4：途经点（最多 3 个，按顺序经过，比如先去加油站）
/// - iOS v0.5.2：打开高德多路线导航模式（途中才会推荐更快的路线）
/// - iOS v0.16.2.13：到达后圆屏/手机常驻等 OK，不再定时发 C 清屏（配对 musicA.12）
/// - iOS v0.6：规划失败自动重试一次 + 可点“重新规划”；模拟导航暂停 / 调速；首页剩余里程；
///   导航中也把前方 1 公里的道路安全设施（急弯、事故多发、落石、村庄…，来自高德路线数据）画在小地图上
final class NaviBridge: NSObject, ObservableObject {
    static let shared = NaviBridge()

    @Published var calculating = false
    @Published var routeReady = false
    @Published var navigating = false
    @Published var info = "（还没开始导航）"
    @Published var routeSummary = ""
    // 给界面看
    @Published var uiDir = ""
    @Published var uiDist = -1
    @Published var uiSpeed = 0
    @Published var uiRoad = ""
    /// 手表端用：当前路段序号（同一方向连续两次转弯也能分开提醒）
    private var curSeg = -1
    @Published var uiSuggestMin = 0                 // 更快路线能省几分钟（0 = 没有）
    @Published var uiRemainM = 0                    // iOS v0.6 剩余里程（米）、剩余时间（秒），首页显示
    @Published var uiRemainS = 0
    private var watchLights = 0                     // 手表端信息条：全程剩余红绿灯数
    @Published var uiTrafficSegs: [[Int]] = []      // 整合版：全程路况分段 [起点米,终点米,状态]（1畅通 2缓行 3拥堵 4严重），自绘光柱用
    @Published var uiRouteTotalM = 0                // 全程总长（米），光柱比例尺
    @Published var planFailed = false               // iOS v0.6 规划失败 / 超时：界面上显示“重新规划”
    // iOS v0.6 模拟导航：暂停 / 继续、车速 40 → 60 → 100 → 150 循环
    @Published private(set) var emulating = false
    @Published private(set) var emuPaused = false
    @Published private(set) var emuSpeed = 60
    private static let EMU_SPEEDS = [40, 60, 100, 120]
    // 调试信息
    @Published var laneRaw = "（还没收到车道信息）"
    @Published var camRaw = "（还没收到电子眼信息）"
    @Published var extraInfo = ""
    // iOS 0.16.2.22 路口放大图（高德 showCrossImage）+ 灯态接口探测
    @Published var crossImage: UIImage?
    @Published var crossDebug = "（还没收到路口图）"
    /// GPS/定位诊断（导航中每帧更新，去重后只显示变化）：定位不动/车速 0 时看这里。
    @Published var gpsDebug = "GPS 诊断待机"
    private var lastGpsLog = ""
    private var lastLocAt = Date.distantPast
    // 0.16.2.266 航向外推锚点：定位约 1Hz，tick 5Hz 按角速度外推航向/位置发 #p
    private var poseAnchor: (lat: Double, lng: Double, heading: Double, kmh: Int, at: Date)?
    private var yawRateDegS = 0.0
    private var lastPosePushAt = Date.distantPast

    private func gpsLog(_ s: String) {
        if s != lastGpsLog {
            lastGpsLog = s
            gpsDebug = s
        }
    }
    @Published var apiProbe = "（还没探测灯态接口）"
    private var crossSeq = 0
    private var probedSignalAPI = false
    @Published var showArrived = false              // 刚到达：手机显示短提示后自动回主页（musicA.21）；圆屏仍等设备端 OK
    private var arriveSeq = 0
    // iOS v0.3 选路线
    struct RouteOption: Identifiable {
        let id: Int                                 // 高德的路线编号
        let label: String
        let timeS: Int, length: Int, lights: Int, toll: Int
        let coords: [CLLocationCoordinate2D]
    }
    @Published var routeOptions: [RouteOption] = []
    @Published var selectedRouteID = -1
    @Published var shareMatch = ""                  // 和分享路线的吻合程度
    @Published private(set) var shareRoute: AmapShare.Route?
    // 0.16.2.182：手动起点（高德坐标）。nil = 用当前定位；replan 会沿用，切“不走高速”不丢起点。
    @Published private(set) var manualStart: (lat: Double, lng: Double)? = nil
    @Published var manualStartName = "我的位置"
    struct Via { let name: String; let lat: Double; let lng: Double }
    @Published private(set) var vias: [Via] = []     // iOS v0.4 途经点（分享的路线自带途经点，不用这个）
    var destCoord: CLLocationCoordinate2D? { destLat.isNaN ? nil : CLLocationCoordinate2D(latitude: destLat, longitude: destLng) }
    private var destLat = Double.nan, destLng = Double.nan
    private(set) var destName = ""   // 0.16.2.266 一键联动拉起高德时带的目的地名称
    private var planSeq = 0
    private var lastRouteDoneAt = Date.distantPast
    private var lastRouteDoneSeq = -1   // 0.16.2.220（L1）routeDone 代际去重
    // iOS v0.3 巡航
    @Published var cruising = false
    @Published var cruiseRaw = "（还没收到巡航数据）"

    private var manager: AMapNaviDriveManager { AMapNaviDriveManager.sharedInstance() }
    private var attached = false
    private let arrival = ArrivalPolicy()
    private var sessionCallbacks: NaviSessionCallbacks?

    // Each SDK delegate captures its own generation. Queued or retained old delegates
    // cannot finish, restart, or publish guidance for a newer trip.
    private func installCallbacks() {
        let m = manager
        if let old = sessionCallbacks?.asRepresentative { m.removeDataRepresentative(old) }
        m.delegate = nil
        let callbacks = NaviSessionCallbacks(bridge: self, token: arrival.generation)
        sessionCallbacks = callbacks
        m.delegate = callbacks.asDelegate
        if let r = callbacks.asRepresentative { m.addDataRepresentative(r) }
        probeSignalAPI()          // iOS 0.16.2.22：每次开导航前探一次灯态接口（只探一次）
    }

    func acceptsCallback(_ token: UInt64) -> Bool { arrival.acceptsCallbacks(token) }
    func performCallback(_ token: UInt64, _ body: (NaviBridge) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard arrival.acceptsCallbacks(token) else { return }
        body(self)
    }

    private func invalidateArrival() {
        arriveSeq += 1
        showArrived = false
    }

    private static let TICK = 0.2                   // 推算频率：每秒 5 次
    private static let MAX_PREDICT = 1.2            // 超过 1.2 秒没新数据就不再推算，减少急停时的误差
    private static let CAMERA_TIMEOUT = 90.0        // 90 秒没有任何更新就不再显示测速牌
    private static let LIGHT_SHOW_M = 300           // 红绿灯 300 米以内才在圆屏上显示

    // 推算用
    private var curDir = ""
    private var curAngle: Int?                       // 当前路口的实际转弯角度（度），算不出来时为 nil
    private var angleKey = ""
    private var lastRouteKey = ""                    // 已发给小地图的路线
    private var baseDist = 0
    private var baseAt = Date()
    private var speedMps = 0.0
    private var speedKmhNow = 0
    // 0.16.2.220：4s 沿路线滑窗速度 + 路线插值吸附位姿（弱星/网络定位时与手机 AMapNaviDriveView 1:1 同步）
    private var routeProgKey = ""
    private var routeProgSamples: [(progressM: Double, at: Date)] = []
    private var lastRoutePose: (lat: Double, lng: Double, bearing: Double, at: Date)? = nil
    private var naviInfoPrevRawDist = -1
    private var naviInfoPrevStep = -1
    private var naviInfoPrevAt = Date.distantPast
    private var naviInfoSpeedMps: Double? = nil
    private var naviInfoSpeedAt = Date.distantPast
    private var naviInfoSmoothedSpeedMps = 0.0
    private var shownDir = ""
    private var shownDist = -1
    private var lastSent = ""
    private var tick: Timer?
    private var lastRoadText = ""
    private var lastBottomText = ""
    private var tripMeters = 0.0, tripMaxKmh = 0, tripStarted = Date()
    private var tripPosition: (lat: Double,lng: Double)?
    private var lastTrip = ""
    private var lastSpeedMsg = ""
    private var rerouting = false
    private var myLat = Double.nan, myLng = Double.nan
    var lastLocation: CLLocation? {
        myLat.isNaN ? nil : CLLocation(latitude: myLat, longitude: myLng)
    }
    // 红绿灯
    private var lightBase = -1                       // 最近一次算出的前方红绿灯距离（米，-1 = 没有）
    private var lightAt = Date()
    private var lastLightMsg = ""
    // musicA.142: 高架/桥梁悬浮（按当前 link 路名判断）
    private var lastElev = -1
    // 测速（正在跟踪的测速点）
    private var lastCamMsg = ""
    private var lastCamAt = Date.distantPast
    private var camLimit = 0
    private var camLat = 0.0, camLng = 0.0
    private var camMinDist = Int.max
    private var lastCamMapMsg = ""
    /// 小地图上的一个电子眼 / 道路安全提示点
    struct MapPt { let x: Int, y: Int, spd: Int, icon: Int, dist: Int; var at = Date() }
    private var camPts: [MapPt] = []                 // 导航中的电子眼
    private var cruiseCamPts: [MapPt] = []           // 巡航中的电子眼
    private var facPts: [String: MapPt] = [:]        // 道路安全提示（按位置合并，20 秒没更新就去掉）
    private let cruiseIdle = CruiseIdleTimer()
    private var cruiseTick: Timer?
    private var cruiseHeading = 0.0
    // iOS v0.6 导航中的道路安全设施：路线上每个设施离路线起点多远（米）、位置、图标；当前前方 1 公里内的画在小地图上
    private var routeFacs: [(along: Double, lat: Double, lng: Double, icon: Int)] = []
    private var routeFacKey = ""
    private var navFacPts: [MapPt] = []
    // 车道、路况、GPS、更快路线
    private var lastLaneMsg = ""
    private var lastTrafficMsg = ""
    private var lastTrafficAt = Date.distantPast
    private var gpsWeakSent = false
    private weak var suggestRoute: AMapNaviRoute?
    private var suggestTimer: Timer?

    /// 测速提前提醒：按车速留出约 20 秒反应时间，最少 500 米，最多 1000 米
    private var cameraRange: Int { min(1000, max(500, Int(Double(speedKmhNow) / 3.6 * 20))) }

    /// iOS v0.7 填了（或换了）高德 key：导航模块在没有 key 时初始化过，不会自己换 key，
    /// 销毁重建一次，用新 key 重新初始化（导航、巡航中不动，等下次）
    func rebuildManager() {
        if navigating || cruising || WebMotorSession.shared.running { return }
        if attached {
            let m = manager
            arrival.cancel(arrival.generation)
            if let r = sessionCallbacks?.asRepresentative { m.removeDataRepresentative(r) }
            sessionCallbacks = nil
            m.delegate = nil
            attached = false
        }
        let ok = AMapNaviDriveManager.destroyInstance()
        extraInfo = ok ? "已用新的高德 key 重新初始化导航" : "导航模块没能重建，重启一次 App 新 key 就生效了"
        routeReady = false; routeOptions = []; selectedRouteID = -1
        attach()
    }

    func attach() {
        if attached { return }
        WebRouteMetadata.shared.stop()
        attached = true
        let m = manager
        // Runtime protocol registration lives on the per-session callback relay.
        arrival.preparePlan()
        installCallbacks()
        m.allowsBackgroundLocationUpdates = true
        m.pausesLocationUpdatesAutomatically = false
        // 0.16.2.193：规划阶段与模拟导航不接管外部定位，仅在真实 GPS 导航 start(emulate: false) 时开启
        m.enableExternalLocation = false
        m.isUseInternalTTS = false              // 高德自己的播报关掉，文字交给我们念（播报时压低音乐）
        // 多路线导航模式：导航途中高德才会推荐更快的路线（onSuggestChangeMainNaviRoute）。
        // 要在算路前设置；还要求多路线策略、没有途经点、起终点直线 80 公里以内，否则高德自动按单路线导航
        m.setMultipleRouteNaviMode(true)
        m.updateCameraInfo = true
        m.updateTrafficInfo = true
    }

    /// Relinquish planning callbacks while independent guidance reads static camera metadata.
    /// The next SDK plan calls attach() and installs a new arrival/callback generation.
    func releaseForWebMetadata() -> Bool {
        guard !navigating, !cruising else { return false }
        planSeq += 1; arrival.cancel(arrival.generation)
        if let callbacks=sessionCallbacks?.asRepresentative { manager.removeDataRepresentative(callbacks) }
        sessionCallbacks=nil;manager.delegate=nil;attached=false
        calculating=false;routeReady=false;routeOptions=[];selectedRouteID = -1
        return true
    }

    // MARK: - 路线和导航

    /// 现在的位置（高德坐标）：导航/巡航中优先用导航定位；空闲时优先用手机实时 GPS（避免模拟导航结束后残留在模拟终点）
    func myPosition() -> (lat: Double, lng: Double)? {
        if (navigating || cruising), !myLat.isNaN { return (myLat, myLng) }
        if let l = LocationService.shared.location {
            let g = MapGeo.wgsToGcj(l.coordinate.latitude, l.coordinate.longitude)
            return (g.lat, g.lng)
        }
        if !myLat.isNaN { return (myLat, myLng) }
        return nil
    }

    /// 0.16.2.182：设自定义起点（高德坐标），并重规划现有目的地
    func setStart(lat: Double, lng: Double, name: String) {
        manualStart = (lat, lng)
        manualStartName = name
        if !destLat.isNaN { replan() }
    }

    /// 0.16.2.182：起点恢复为当前定位，并重规划
    func useMyLocationAsStart() {
        manualStart = nil
        manualStartName = "我的位置"
        if !destLat.isNaN { replan() }
    }

    /// 规划去 (lat, lng)（高德坐标）的路线。share 不为 nil 时按导入的高德分享路线走（沿路挑途经点，只要一条）；
    /// 否则一次规划最多 3 条（躲避拥堵），“不走高速”看设置。
    func plan(toLat lat: Double, lng: Double, name: String = "", share: AmapShare.Route? = nil) {
        guard !navigating,!WebMotorSession.shared.running else { return }
        attach()
        let replacing = !destLat.isNaN
        destLat = lat; destLng = lng; destName = name
        shareRoute = share
        if share != nil || replacing { vias = [] }   // 更换目的地或导入分享路线时清空旧途经点；首次选终点保留已填途经点
        replan()
    }

    /// 加一个途经点（最多 3 个），重新规划
    func addVia(name: String, lat: Double, lng: Double) {
        if vias.count >= 3 || shareRoute != nil { return }
        vias.append(Via(name: name, lat: lat, lng: lng))
        if !destLat.isNaN { replan() }
    }

    /// 0.16.2.247：移除指定途经点并重规划
    func removeVia(at index: Int) {
        guard vias.indices.contains(index), shareRoute == nil else { return }
        vias.remove(at: index)
        if !destLat.isNaN { replan() }
    }

    func clearVias() {
        if vias.isEmpty { return }
        vias = []
        if !destLat.isNaN { replan() }
    }

    /// 0.16.2.247：交换起终点（同时反转途经点顺序并重规划）
    func swapEndpoints(destLat newStartLat: Double, destLng newStartLng: Double, destName: String) -> SearchService.Place? {
        guard !navigating, !WebMotorSession.shared.running else { return nil }
        let oldStart: (lat: Double, lng: Double, name: String)
        if let m = manualStart {
            oldStart = (m.lat, m.lng, manualStartName)
        } else if let me = myPosition() {
            oldStart = (me.lat, me.lng, "我的位置")
        } else {
            return nil
        }
        attach()
        manualStart = (newStartLat, newStartLng)
        manualStartName = destName
        destLat = oldStart.lat
        destLng = oldStart.lng
        self.destName = oldStart.name
        shareRoute = nil
        vias.reverse()
        replan()
        return SearchService.Place(name: oldStart.name, address: "", lat: oldStart.lat, lng: oldStart.lng)
    }

    /// 不去这个目的地了（换目的地）
    func clearPlan() {
        if navigating { return }
        let holdingArrival = arrival.canClearArrival(arrival.generation)
        arrival.cancel(arrival.generation)
        if holdingArrival { manager.stopNavi() }
        invalidateArrival()
        MapFeeder.shared.onNaviEnd()
        planSeq += 1
        destLat = .nan; destLng = .nan
        shareRoute = nil; vias = []
        manualStart = nil; manualStartName = "我的位置"   // 0.16.2.182：重置时起点回落到定位
        calculating = false; routeReady = false; planFailed = false
        routeOptions = []; selectedRouteID = -1; shareMatch = ""; routeSummary = ""
        info = "（还没开始导航）"
    }

    /// 按上次的目的地重新规划（比如切换了“不走高速”）
    func replan(retry: Int = 1) {
        guard !destLat.isNaN, !navigating, !WebMotorSession.shared.running else { return }
        planFailed = false
        MapFeeder.shared.onNaviEnd()
        if cruising { stopCruise() }
        let holdingArrival = arrival.canClearArrival(arrival.generation)
        arrival.cancel(arrival.generation)
        if holdingArrival { manager.stopNavi() }
        arrival.preparePlan()
        invalidateArrival()
        installCallbacks()
        guard let end = AMapNaviPoint.location(withLatitude: CGFloat(destLat), longitude: CGFloat(destLng)) else { return }
        planSeq += 1
        calculating = true
        routeReady = false
        routeOptions = []; selectedRouteID = -1; shareMatch = ""
        let avoid = Settings.shared.avoidHighway
        let avoidTolls = Settings.shared.avoidTolls
        let me = myPosition()
        // 0.16.2.182：手动起点优先，否则用当前定位（分享路线的途经点仍按真实位置算）
        let origin = manualStart ?? me
        var wps: [AMapNaviPoint] = []
        let strategy: AMapNaviDrivingStrategy
        if let sr = shareRoute {
            wps = AmapShare.waypoints(sr, myLat: me?.lat ?? .nan, myLng: me?.lng ?? .nan)
                .compactMap { AMapNaviPoint.location(withLatitude: CGFloat($0.lat), longitude: CGFloat($0.lng)) }
            strategy = ConvertDrivingPreferenceToDrivingStrategy(false, false, avoid, false, false)   // 不躲拥堵，免得绕开原路线
            info = "正在按高德分享的路线规划（\(wps.count) 个途经点）…"
        } else {
            wps = vias.compactMap { AMapNaviPoint.location(withLatitude: CGFloat($0.lat), longitude: CGFloat($0.lng)) }
            strategy = ConvertDrivingPreferenceToDrivingStrategy(true, true, avoid, avoidTolls, false) // 多条路线 + 躲避拥堵 + 偏好避收费
            info = vias.isEmpty ? "正在规划路线…" : "正在规划路线（途经 \(vias.count) 个地方）…"
        }
        let ok: Bool
        if let o = origin, let start = AMapNaviPoint.location(withLatitude: CGFloat(o.lat), longitude: CGFloat(o.lng)) {
            ok = manager.calculateDriveRoute(withStart: [start], end: [end], wayPoints: wps, drivingStrategy: strategy)
        } else {
            ok = manager.calculateDriveRoute(withEnd: [end], wayPoints: wps, drivingStrategy: strategy)
        }
        let seq = planSeq
        if !ok {
            calculating = false
            if retry > 0 {                          // 导航引擎可能还没准备好：1.5 秒后自动再试一次（和安卓一样）
                info = "规划路线没能开始，马上自动再试一次…"
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let self = self, seq == self.planSeq else { return }
                    self.replan(retry: retry - 1)
                }
            } else {
                planFailed = true
                info = "规划路线没能开始（还没定位？检查定位权限和高德 key）"
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self = self, seq == self.planSeq, self.calculating else { return }
            self.calculating = false
            self.planFailed = true
            self.info = "规划超时"
        }
    }

    /// 选一条路线（开始导航时用这条）
    func select(routeID: Int) {
        selectedRouteID = routeID
        _ = manager.selectNaviRoute(withRouteID: routeID)
        if let o = routeOptions.first(where: { $0.id == routeID }) {
            routeSummary = "\(NaviBridge.distText(o.length))，约 \(NaviBridge.durText(o.timeS))"
            MapFeeder.shared.prepareRoute(key: "selected-\(routeID)", coords: o.coords.map { (lat: $0.latitude, lng: $0.longitude) })
        }
        checkShareMatch()
    }

    static func distText(_ m: Int) -> String { m >= 1000 ? String(format: "%.1f 公里", Double(m) / 1000) : "\(m) 米" }
    static func durText(_ s: Int) -> String {
        let m = max(1, (s + 30) / 60)
        return m >= 60 ? "\(m / 60) 小时 \(m % 60) 分" : "\(m) 分钟"
    }

    /// 比较 SDK 算出的路线和分享的路线，结果写在 shareMatch
    private func checkShareMatch() {
        guard let sr = shareRoute, let o = routeOptions.first(where: { $0.id == selectedRouteID }) else { return }
        let me = myPosition()
        let sdk = o.coords.map { (lat: $0.latitude, lng: $0.longitude) }
        let seq = planSeq
        shareMatch = "正在比较和分享路线的吻合程度…"
        DispatchQueue.global(qos: .userInitiated).async {
            let r = AmapShare.match(sr, sdk: sdk, myLat: me?.lat ?? .nan, myLng: me?.lng ?? .nan)
            DispatchQueue.main.async {
                guard seq == self.planSeq else { return }
                let pct = Int(r.ratio * 100)
                self.shareMatch = pct >= 95 ? "✓ 和分享的路线吻合 \(pct)%"
                    : "⚠ 和分享的路线吻合 \(pct)%，约 \(NaviBridge.distText(r.bad)) 不一样（地图上橙色虚线是原路线）"
            }
        }
    }

    func start(emulate: Bool) {
        guard routeReady, !navigating, !WebMotorSession.shared.running else { return }
        attach()
        if cruising { endCruiseQuietly() }
        // Stop a previous arrival hold before attaching a new trip's callbacks.
        arrival.cancel(arrival.generation)
        manager.stopNavi()
        if selectedRouteID >= 0 { _ = manager.selectNaviRoute(withRouteID: selectedRouteID) }
        resetState()
        invalidateArrival()
        let token = arrival.begin(simulation: emulate)
        installCallbacks()
        navigating = true // Arm before start: SDK callbacks may be synchronous.
        BadgeBridge.shared.forceExitOnNavigation()
        BleLink.shared.send("C")
        MapFeeder.shared.onNaviStart()
        let me = myPosition()
        ShareGuide.shared.start(shareRoute, avoidHighway: Settings.shared.avoidHighway, emulate: emulate,
                                myLat: me?.lat ?? .nan, myLng: me?.lng ?? .nan)          // 偏航跟随原路线 + 圆屏原路线细线
        emulating = emulate; emuPaused = false
        // 轨迹 Tab：模拟导航全程禁止写入行程
        RideRecorder.shared.setRecordingEnabled(!emulate)
        // 0.16.2.219：真实导航期间不再挂起 App 的 LocationService（原 .211 挂起后手机 GPS 99s 不更新，
        // 高德 mnLocation 断流/弱定位时没有任何兜底）；改为与高德同时以 BestForNavigation 运行，
        // 仍保持 enableExternalLocation = false，不向高德灌外部点。
        manager.enableExternalLocation = false
        if !emulate { LocationService.shared.setPrecise(true) }
        if emulate { emuSpeed = 60; manager.setEmulatorNaviSpeed(Int32(emuSpeed)) }
        let ok = emulate ? manager.startEmulatorNavi() : manager.startGPSNavi()
        if ok && arrival.acceptsGuidance(token) {
            if !emulate { RideRecorder.shared.start("导航") }
            info = emulate ? "模拟导航中" : "导航中"
            // 0.16.2.266 一键联动：真实导航开始后自动拉起桥接版高德带同一目的地
            // （开关+外部读秒双开才生效；延迟 1s 让圆屏先收到首帧再切 App）
            if !emulate, !destLat.isNaN {
                let dLat = destLat, dLng = destLng, dName = destName
                let viaList = vias.map { (name: $0.name, lat: $0.lat, lng: $0.lng) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    AmapAutoLaunch.shared.maybeLaunch(destLat: dLat, destLng: dLng,
                                                      destName: dName, vias: viaList)
                }
            }
            // 0.16.2.226：天气跟随模拟/导航位置；延迟 3s 等模拟定位落到路线起点再查
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Weather.shared.requestSilent() }
            tick?.invalidate()
            tick = Timer(timeInterval: NaviBridge.TICK, repeats: true) { [weak self] _ in
                guard let self = self, self.arrival.acceptsGuidance(token) else { return }
                self.onTick()
            }
            if let tick { RunLoop.main.add(tick, forMode: .common) }   // 审核 L4：滚动地图时 tick 不暂停
            // 0.16.2.221：已移除腾讯导航/静默读秒，国内导航 100% 纯高德单引擎
        } else if !ok && arrival.acceptsGuidance(token) {
            if !emulate { LocationService.shared.setPrecise(false) }
            finish("C", "导航没能开始")
        }
    }

    /// 模拟导航：暂停 / 继续
    func toggleEmuPause() {
        guard navigating, emulating else { return }
        emuPaused.toggle()
        if emuPaused { manager.pauseNavi(); speedMps = 0 } else { manager.resumeNavi() }   // 暂停时不再按车速往前推算距离
    }

    /// 模拟导航车速：40 → 60 → 100 → 150 km/h 循环
    func cycleEmuSpeed() {
        guard navigating, emulating else { return }
        let all = NaviBridge.EMU_SPEEDS
        emuSpeed = all[((all.firstIndex(of: emuSpeed) ?? 0) + 1) % all.count]
        manager.setEmulatorNaviSpeed(Int32(emuSpeed))
    }

    func stop() {
        AmapAutoLaunch.shared.endLink()
        // stopNavi may emit emulator-end immediately. Close the gate first.
        arrival.cancel(arrival.generation)
        manager.stopNavi()
        finish("C", "已退出导航")
    }

    private func finish(_ msg: String, _ text: String, event: ArrivalPolicy.EndEvent? = nil) {
        let token = arrival.generation
        let wasEmulating = emulating
        let arrived = msg == "A,0"
        manager.enableExternalLocation = false
        if arrived {
            guard let event = event, arrival.complete(token, event: event) else { return }
        } else { arrival.cancel(token) }
        RideRecorder.shared.finish()
        RideRecorder.shared.setRecordingEnabled(true)
        LocationService.shared.setPrecise(false)
        MapFeeder.shared.onNaviEnd()
        if wasEmulating {
            // 0.16.2.164：模拟导航结束立即清除模拟坐标与圆屏模拟位姿，恢复手机真实 GPS 定位
            myLat = .nan; myLng = .nan; amapPosHistory.removeAll(); lastStrongFixAt = .distantPast; lastRoutePose = nil
            MapFeeder.shared.clearSimulatedState()
        }
        ShareGuide.shared.stop()
        tick?.invalidate(); tick = nil
        arriveSeq += 1
        showArrived = arrived                       // 先设这个再设 navigating：手机短提示后自动退出
        navigating = false
        emulating = false
        info = text
        shownDir = ""; shownDist = -1
        WatchNavBridge.shared.push(dir: "", dist: -1, road: "", seg: -1,
                                   state: arrived ? "arrive" : "idle", force: true)
        // 导航结束：Live Activity 立即收起（arrived 显示"已到达"，退出显示"导航结束"）。
        NavLiveActivityBridge.update(dir: "", dist: -1, road: "", remainM: 0, eta: 0,
                                     speed: 0, state: arrived ? "arrive" : "idle")
        clearSuggest()
        // ui.5：会话结束先丢掉导航瞬时帧的缓存/队列，再发行程统计与结束帧。
        // 顺序不能反：#O 也属瞬时帧，清完再发才不会被自己丢掉。
        BleLink.shared.dropNavigationTransient()
        if arrived {
            let minutes = max(1,Int(Date().timeIntervalSince(tripStarted)/60))
            BleLink.shared.send("#O\(Int(tripMeters))/\(minutes)/\(tripMaxKmh)")
        }
        send(msg)
        // 0.16.2.13：到达后不再定时发 C。圆屏庆祝 + OK 常驻（musicA.12 亦忽略抢关 C）；
        // 手机到达卡等用户点 OK → exitNavi/stop 再清屏。
        if arrived { manager.stopNavi() }
        // ui.5：退出导航也要清会话态（原来只在到达分支清）。lastSent 等去重缓存若残留，
        // 下一趟导航第一帧恰好相同就会被吞掉。
        resetState()
    }

    private func resetState() {
        tripMeters = 0; tripMaxKmh = 0; tripStarted = Date(); tripPosition = nil
        amapPosHistory.removeAll(); lastStrongFixAt = .distantPast; lastLocAt = .distantPast; lastPosePushAt = .distantPast
        routeProgKey = ""; routeProgSamples.removeAll(); lastRoutePose = nil
        curDir = ""; curAngle = nil; angleKey = ""; lastRouteKey = ""
        baseDist = 0; speedMps = 0
        // 0.16.2.220（审核 M3）：清车速与定位时间戳。旧版不清：新导航开始瞬间
        // 显示上一趟车速；lastLocAt 旧值让手机 GPS 绕过 2.5s 门槛立刻接管。
        speedKmhNow = 0; uiSpeed = 0; lastLocAt = .distantPast; phoneTrackPos = nil
        naviInfoPrevRawDist = -1; naviInfoPrevStep = -1; naviInfoPrevAt = .distantPast
        naviInfoSpeedMps = nil; naviInfoSpeedAt = .distantPast; naviInfoSmoothedSpeedMps = 0
        shownDir = ""; shownDist = -1; lastSent = ""
        lastRoadText = ""; lastBottomText = ""; lastTrip = ""; lastSpeedMsg = ""; rerouting = false
        lightBase = -1; lastLightMsg = ""
        if lastElev != 0 { lastElev = 0; BleLink.shared.send("#ELV,0") }
        lastCamMsg = ""; lastCamAt = .distantPast; camLimit = 0; camMinDist = Int.max; lastCamMapMsg = ""
        camPts = []; cruiseCamPts = []; facPts = [:]; navFacPts = []; routeFacKey = ""; uiRemainM = 0; uiRemainS = 0
        uiTrafficSegs = []; uiRouteTotalM = 0
        lastLaneMsg = ""; lastTrafficMsg = ""; lastTrafficAt = .distantPast; gpsWeakSent = false
        suggestRoute = nil; uiSuggestMin = 0; suggestTimer?.invalidate()
        uiDir = ""; uiDist = -1; uiRoad = ""; extraInfo = ""
    }

    /// 高德转向图标编号 → 圆屏方向代码（和安卓版一样）
    static func iconToDir(_ icon: Int) -> String {
        switch icon {
        case 2, 6, 21: return "L"       // 左转、左后方、环岛左转
        case 3, 7, 22: return "R"       // 右转、右后方、环岛右转
        case 4, 65: return "SL"         // 左前方、靠左
        case 5, 66: return "SR"         // 右前方、靠右
        case 8, 19, 24: return "U"      // 掉头
        case 15: return "A"             // 前方终点提示；不是已到达，发往圆屏时转换为 S
        default: return "S"             // 直行及其他
        }
    }

    private func roundDist(_ d: Int) -> Int { d >= 1000 ? (d + 50) / 100 * 100 : d }

    /// 圆屏/车辆距离提前量；固件 `leadMs` 只负责地图外推，这里同步提前路口距离。
    private func leadS() -> Double { Double(max(0, Settings.shared.leadMs)) / 1000.0 }

    private func send(_ msg: String) {
        if msg != lastSent { lastSent = msg; BleLink.shared.send(msg) }
    }

    private func pushNav(_ dir: String, _ dist: Int, real: Bool) {
        guard arrival.acceptsGuidance(arrival.generation) else { return }
        let d = roundDist(dist)
        // 同一方向下，推算值不让数字往回跳（真实数据来了允许小幅修正）
        if dir == shownDir && shownDist >= 0 && d > shownDist {
            if !real || d - shownDist < 20 { return }
        }
        shownDir = dir; shownDist = d
        // 值不变不写 @Published，避免 5Hz 推算空触发整页 SwiftUI 刷新
        if uiDir != dir { uiDir = dir }
        if uiDist != d { uiDist = d }
        let etaDate = Calendar.current.date(byAdding: .second, value: uiRemainS, to: Date()) ?? Date()
        let etaHH = Calendar.current.component(.hour, from: etaDate)
        let etaMM = Calendar.current.component(.minute, from: etaDate)
        // 外部读秒（UDP 19876）：有过期保护（8 秒没更新不推），state -99 表示当前无读秒
        let lc = ExternalLightStore.shared.currentFields()
        WatchNavBridge.shared.push(dir: dir, dist: d, road: uiRoad, seg: curSeg,
                                   state: dir == "A" ? "arrive" : "nav",
                                   angle: curAngle ?? 0, remainM: uiRemainM,
                                   eta: etaHH * 100 + etaMM, speed: speedKmhNow,
                                   lights: watchLights,
                                   lcState: lc?.state ?? -99, lcSec: lc?.sec ?? -1, lcDist: lc?.dist ?? -1)
        // iPhone 锁屏 Live Activity（灵动岛）同步：内部 1Hz 节流；"A" 只是终点提示，不结束活动。
        NavLiveActivityBridge.update(dir: dir, dist: d, road: uiRoad,
                                     remainM: uiRemainM, eta: etaHH * 100 + etaMM,
                                     speed: speedKmhNow, lights: watchLights, state: "nav")
        // Reserve wire A,0 for a real terminal callback, even when prediction reaches zero.
        let wireDir = ArrivalPolicy.wireDirection(dir)
        send(curAngle != nil ? "\(wireDir),\(d),\(curAngle!)" : "\(wireDir),\(d)")
    }

    /// 两次真实数据之间按车速推算距离；顺便检查测速提示是否过期、每分钟刷新路况
    private func onTick() {
        guard arrival.acceptsGuidance(arrival.generation) else { return }
        // GPS 诊断：仅当高德 mnLocation、路线同步与手机兜底均超过 5 秒无有效定位输出时才报断流
        let latestPoseAt = max(lastLocAt, lastPosePushAt)
        let gap = Int(Date().timeIntervalSince(latestPoseAt))
        if !cruising && latestPoseAt != .distantPast && gap > 5 {
            gpsLog("❌\(gap)s 没有定位帧 | " + LocationService.shared.debugStatus)
        }
        let el = Date().timeIntervalSince(baseAt)
        if speedMps > 0.5 && el < NaviBridge.MAX_PREDICT && !curDir.isEmpty {
            pushNav(curDir, max(0, Int((Double(baseDist) - speedMps * (el + leadS())).rounded())), real: false)
            if lightBase >= 0 {
                pushLight(max(0, Int((Double(lightBase) - speedMps * (Date().timeIntervalSince(lightAt) + leadS())).rounded())))
            }
        }
        trackCamera()
        pushPredictedPose()
        if Date().timeIntervalSince(lastTrafficAt) > 60 { pushTraffic(nil) }
    }

    // MARK: - 路口实际转弯角度

    /// 方位角：0 = 正北，顺时针为正（度）
    private static func bearing(_ lat1: Double, _ lng1: Double, _ lat2: Double, _ lng2: Double) -> Double {
        let k = Double.pi / 180
        let x = (lng2 - lng1) * cos((lat1 + lat2) / 2 * k)
        return atan2(x, lat2 - lat1) * 180 / .pi
    }

    /// 两点间距离（米），短距离用平面近似足够
    static func distM(_ lat1: Double, _ lng1: Double, _ lat2: Double, _ lng2: Double) -> Double {
        let k = Double.pi / 180
        let x = (lng2 - lng1) * k * cos((lat1 + lat2) / 2 * k)
        let y = (lat2 - lat1) * k
        return (x * x + y * y).squareRoot() * 6_371_000.0
    }

    /// 用路线坐标算当前路段终点（下一个路口）的转弯角度：进路口前 30 米的方向 → 出路口后 30 米的方向。
    /// 负数 = 向左，正数 = 向右。只对左转/右转/左前/右前计算；算不出来或方向对不上时返回 nil（圆屏用默认角度）。
    private func turnAngle(step: Int, icon: Int, dir: String) -> Int? {
        if !["L", "R", "SL", "SR"].contains(dir) { return nil }
        let fallback: Int? = icon == 6 ? -135 : (icon == 7 ? 135 : nil)   // 左后方 / 右后方
        guard let segs = manager.naviRoute?.routeSegments, step >= 0, step + 1 < segs.count else { return fallback }
        let inC = segs[step].coordinates, outC = segs[step + 1].coordinates
        if inC.count < 2 || outC.count < 2 { return fallback }
        func ll(_ p: AMapNaviPoint) -> (Double, Double) { (Double(p.latitude), Double(p.longitude)) }
        let j = ll(inC[inC.count - 1])
        // 往回走 30 米找进路口方向的起点
        var a = ll(inC[inC.count - 2]), acc = 0.0
        for i in stride(from: inC.count - 1, through: 1, by: -1) {
            let p = ll(inC[i]), q = ll(inC[i - 1])
            acc += NaviBridge.distM(p.0, p.1, q.0, q.1)
            a = q
            if acc >= 30 { break }
        }
        // 往前走 30 米找出路口方向的终点
        var b = ll(outC[1]); acc = 0
        for i in 0..<(outC.count - 1) {
            let p = ll(outC[i]), q = ll(outC[i + 1])
            acc += NaviBridge.distM(p.0, p.1, q.0, q.1)
            b = q
            if acc >= 30 { break }
        }
        var t = NaviBridge.bearing(j.0, j.1, b.0, b.1) - NaviBridge.bearing(a.0, a.1, j.0, j.1)
        while t > 180 { t -= 360 }
        while t <= -180 { t += 360 }
        let left = dir == "L" || dir == "SL"
        // 方向对不上（比如高德说左转，几何上却是右转）就不用
        if left && t > -10 { return fallback }
        if !left && t < 10 { return fallback }
        let mag = min(150, max(20, abs(t)))
        let r = Int((mag / 5).rounded()) * 5                 // 取到 5 度，避免箭头抖动
        return left ? -r : r
    }

    // MARK: - 路名、底部信息、行程

    private func updateTexts(dir: String, curRoad: String, nextRoad: String, remainM: Int, remainS: Int, lights: Int) {
        let road: String
        // 0.16.2.199：样式 16/17 平时显示当前行驶路名，距下个路口 <= 500m 时切为「进入 XX路」
        let glassTheme = Settings.shared.theme == 16 || Settings.shared.theme == 17
        if glassTheme {
            if baseDist > 0 && baseDist <= 500 && !nextRoad.isEmpty {
                road = "进入 \(nextRoad)"
            } else if !curRoad.isEmpty {
                road = curRoad
            } else if !nextRoad.isEmpty {
                road = "进入 \(nextRoad)"
            } else {
                road = ""
            }
        } else if dir == "A" { road = "前方为目的地" }
        else if dir == "S" && !curRoad.isEmpty { road = "沿 \(curRoad) 直行" }
        else if !nextRoad.isEmpty { road = "进入 \(nextRoad)" }
        else { road = "" }
        uiRoad = road
        if road != lastRoadText {
            lastRoadText = road
            if glassTheme { TextImage.send(slot: 0, road, maxW: 300, size: 36, minSize: 26) }
            else { TextImage.send(slot: 0, road, maxW: 290, size: 26, minSize: 18) }
        }
        let km = remainM >= 1000 ? String(format: "%.1fkm", Double(remainM) / 1000) : "\(remainM)m"
        let eta = Calendar.current.date(byAdding: .second, value: remainS, to: Date()) ?? Date()
        let hh = Calendar.current.component(.hour, from: eta), mm = Calendar.current.component(.minute, from: eta)
        watchLights = lights
        var bottom = String(format: "%@ · %02d:%02d到达", km, hh, mm)
        if lights > 0 { bottom += " · \(lights)个红绿灯" }
        if bottom != lastBottomText {
            lastBottomText = bottom
            TextImage.send(slot: 1, bottom, maxW: 240, size: 19, minSize: 15)
        }
        let rm = remainM >= 1000 ? (remainM + 50) / 100 * 100 : remainM
        let trip = "#e,\(rm),\(hh * 100 + mm),\(max(0, lights))"
        if trip != lastTrip { lastTrip = trip; BleLink.shared.send(trip) }
    }

    // MARK: - 前方红绿灯

    /// 算到前方下一个红绿灯还有多少米（1 公里内找不到返回 nil）。
    /// 高德路线由“路段(segment) → 小段(link)”组成，每个 link 标明终点有没有红绿灯；
    /// 当前 link 剩余长度 = 当前路段剩余距离 − 本路段后面几个 link 的长度。
    private func nextLightDist(step: Int, curLink: Int, stepRemain: Int) -> Int? {
        guard curLink >= 0, let segs = manager.naviRoute?.routeSegments, step >= 0, step < segs.count else { return nil }
        var ls = segs[step].links
        if curLink >= ls.count { return nil }
        var after = 0
        for k in (curLink + 1)..<max(curLink + 1, ls.count) { after += ls[k].length }
        var acc = max(0, stepRemain - after)
        if ls[curLink].isHadTrafficLights { return acc }
        var s = step, k = curLink + 1
        while acc <= 1000 {
            if k >= ls.count {
                s += 1
                if s >= segs.count { return nil }
                ls = segs[s].links
                k = 0
                continue
            }
            acc += ls[k].length
            if ls[k].isHadTrafficLights { return acc }
            k += 1
        }
        return nil
    }

    /// 整条路线上所有红绿灯的位置：优先用高德直接给的，没有就取“有红绿灯的小段”的终点
    private func routeLights(_ r: AMapNaviRoute) -> [(lat: Double, lng: Double)] {
        if let pts = r.routeTrafficLights, !pts.isEmpty { return pts.map { (Double($0.latitude), Double($0.longitude)) } }
        var out: [(lat: Double, lng: Double)] = []
        for s in r.routeSegments {
            for l in s.links where l.isHadTrafficLights {
                if let p = l.coordinates.last { out.append((Double(p.latitude), Double(p.longitude))) }
            }
        }
        return out
    }

    /// musicA.142: 高架/桥梁判定——只看当前 link 路名：
    /// 命中就让圆屏把车和路线浮起来（1 = 高架抬 14px，2 = 匝道/中小桥抬 8px）。
    private func pushElevated(_ road: String) {
        let el: Int
        if road.contains("高架") || road.contains("立交") || road.contains("跨线") || road.contains("大桥") {
            el = 1
        } else if road.contains("匝道") || road.contains("桥") {
            el = 2
        } else {
            el = 0
        }
        if el != lastElev { lastElev = el; BleLink.shared.send("#ELV,\(el)") }
    }

    private func pushLight(_ d: Int) {
        let show = d >= 0 && d <= NaviBridge.LIGHT_SHOW_M
        let m = show ? "#g,\((d + 5) / 10 * 10)" : "#g"
        if m != lastLightMsg { lastLightMsg = m; BleLink.shared.send(m) }
    }

    // MARK: - 测速

    /// 每 0.2 秒：用当前位置算到测速点的直线距离，经过之后自动消失
    private func trackCamera() {
        if camLimit <= 0 { return }
        if Date().timeIntervalSince(lastCamAt) > NaviBridge.CAMERA_TIMEOUT { clearCamera(); return }
        if camLat == 0 || myLat.isNaN { return }
        let d = Int(NaviBridge.distM(myLat, myLng, camLat, camLng).rounded())
        if d > cameraRange + 150 { clearCamera(); return }
        // 离测速点最近时不到 60 米，之后又远离 30 米以上 → 已经经过
        if camMinDist < 60 && d > camMinDist + 30 { clearCamera(); return }
        updateCamDist(d)
    }

    private func updateCamDist(_ d: Int) {
        if d < camMinDist { camMinDist = d }
        let m = "#k,\(camLimit),\((d + 5) / 10 * 10)"
        if m != lastCamMsg { lastCamMsg = m; BleLink.shared.send(m) }
    }

    private func clearCamera() {
        camLimit = 0
        camMinDist = Int.max
        if lastCamMsg != "#k" { lastCamMsg = "#k"; BleLink.shared.send("#k") }
    }

    /// 电子眼类型 → 圆屏图标编号（和固件 CAM_ICONS 一致）：
    /// 0 电子眼 1 监控 2 测速 3 闯红灯 4 违章拍照 5 公交道 6 应急车道 7 非机动车道 8 区间起点 9 区间终点 10 流动测速 11 ETC
    static func camIcon(_ type: Int) -> Int {
        [0: 2, 1: 1, 2: 3, 3: 4, 4: 5, 5: 6, 6: 7, 8: 8, 9: 9, 10: 10, 11: 11][type] ?? 0
    }
    private static let CAM_NAMES = ["电子眼", "监控", "测速", "闯红灯", "违章拍照", "公交道", "应急车道", "非机动车道",
                                    "区间起点", "区间终点", "流动测速", "ETC"]

    /// 高德道路设施类型（AMapNaviRoadFacilityType）→ 圆屏图标（16 急弯 18 事故多发 21 村庄 23 落石 25 注意）；限速标志、货车类的不画
    private static func roadFacIcon(_ t: Int) -> Int? {
        switch t {
        case 3, 4, 5: return 16                 // 急转弯、反向转弯、连续转弯
        case 6: return 18                       // 事故多发地
        case 7: return 23                       // 注意落石
        case 12: return 21                      // 村庄
        case 1, 2, 8, 9, 13, 14, 15, 16: return 25   // 合流、铁路道口、易滑、变窄、横风区
        default: return nil
        }
    }

    /// 导航中：路线变了就算一遍路线上每个道路设施的位置（离起点多远）；每次导航信息挑出前方 1 公里内的画在小地图上
    private func updateRouteFacilities(_ r: AMapNaviRoute, key: String, remain: Int) {
        if key != routeFacKey {
            routeFacKey = key
            routeFacs = []
            let pts = r.routeCoordinates
            if pts.count >= 2, let facs = r.roadFacilityInfo, !facs.isEmpty {
                var cum = [Double](repeating: 0, count: pts.count)
                for i in 1..<pts.count {
                    cum[i] = cum[i - 1] + NaviBridge.distM(Double(pts[i - 1].latitude), Double(pts[i - 1].longitude),
                                                         Double(pts[i].latitude), Double(pts[i].longitude))
                }
                for f in facs {
                    guard let icon = NaviBridge.roadFacIcon(f.type.rawValue), let c = f.coordinate else { continue }
                    let la = Double(c.latitude), lo = Double(c.longitude)
                    var best = Double.greatestFiniteMagnitude, bi = 0
                    for i in 0..<pts.count {
                        let d = NaviBridge.distM(la, lo, Double(pts[i].latitude), Double(pts[i].longitude))
                        if d < best { best = d; bi = i }
                    }
                    if best < 80 { routeFacs.append((cum[bi], la, lo, icon)) }
                }
            }
        }
        let done = Double(r.routeLength - remain)          // 已经走了多远
        var pts: [MapPt] = []
        for f in routeFacs {
            let ahead = f.along - done
            if ahead < -20 || ahead > 1000 { continue }
            guard let p = MapFeeder.shared.toFrame(f.lat, f.lng) else { continue }
            pts.append(MapPt(x: p.x, y: p.y, spd: 0, icon: f.icon, dist: max(0, Int(ahead))))
        }
        let changed = pts.map { "\($0.x),\($0.y)" } != navFacPts.map { "\($0.x),\($0.y)" }
        navFacPts = pts
        if changed { pushCamMap() }
    }

    /// 前方 1 公里内的电子眼（和巡航时的道路安全提示）画在小地图上："#c,坐标系,x,y,限速,图标,..."（最近的 10 个）
    private func pushCamMap() {
        let fid = MapFeeder.shared.frame?.id
        let all = (camPts + cruiseCamPts + Array(facPts.values) + navFacPts).sorted { ($0.dist < 0 ? 99_999 : $0.dist) < ($1.dist < 0 ? 99_999 : $1.dist) }.prefix(10)
        var m = "#c"
        if let fid = fid, !all.isEmpty {
            m += ",\(fid)"
            for p in all { m += ",\(p.x),\(p.y),\(p.spd),\(p.icon)" }
        }
        if m != lastCamMapMsg { lastCamMapMsg = m; BleLink.shared.send(m) }
    }

    // MARK: - 车道

    /// 高德的车道字符串（"1|0|0|4" 背景、"255|0|0|0" 推荐）→ "#j,1f00004…"（每条车道两个十六进制数）
    private func onLanes(back: String, select: String) {
        let bg = back.split(separator: "|").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 255 }
        let fr = select.split(separator: "|").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 255 }
        var n = bg.firstIndex(of: 255) ?? bg.count
        n = min(n, 8)
        var sb = ""
        for i in 0..<n {
            let b = bg[i], f = i < fr.count ? fr[i] : 255
            sb += (0...14).contains(b) ? String(b, radix: 16) : "f"
            sb += (0...14).contains(f) ? String(f, radix: 16) : "f"
        }
        let m = n > 0 ? "#j,\(sb)" : "#j"
        laneRaw = "车道 \(n) 条：背景 \(back)，推荐 \(select)（编码 \(sb)）"
        if m != lastLaneMsg { lastLaneMsg = m; BleLink.shared.send(m) }
    }

    // MARK: - 路况、重新规划、GPS、更快路线

    /// 路况：只发不畅通的路段（2 缓行、3 拥堵、4 严重拥堵）："#u,起点米,终点米,状态,..."（米 = 离路线起点）
    private func pushTraffic(_ list: [AMapNaviTrafficStatus]?) {
        lastTrafficAt = Date()
        guard let list = list ?? manager.getTrafficStatuses() else { return }
        var segs: [[Int]] = []
        var pos = 0
        for o in list {
            let len = o.length, st = o.status.rawValue
            if st >= 2 && st <= 4 && len > 0 {
                if let last = segs.last, last[2] == st, last[1] >= pos - 5 { segs[segs.count - 1][1] = pos + len }
                else { segs.append([pos, pos + len, st]) }
            }
            pos += len
        }
        var m = "#u"
        for sg in segs {
            let part = ",\(sg[0]),\(sg[1]),\(sg[2])"
            if m.count + part.count > 480 { break }
            m += part
        }
        if m != lastTrafficMsg { lastTrafficMsg = m; BleLink.shared.send(m) }
        // 自绘光柱：把拥堵段之间的空隙补成畅通段，覆盖全程 [0, pos]
        var full: [[Int]] = []
        var cursor = 0
        for sg in segs {
            if sg[0] > cursor { full.append([cursor, sg[0], 1]) }
            full.append(sg)
            cursor = sg[1]
        }
        if pos > cursor { full.append([cursor, pos, 1]) }
        if full != uiTrafficSegs { uiTrafficSegs = full }
        if pos != uiRouteTotalM { uiRouteTotalM = pos }
    }

    /// 圆屏上显示 / 收起 “REROUTING”（重新规划中，只在导航进行中）
    func setRerouting(_ on: Bool) {
        if on && !navigating { return }
        if on == rerouting { return }
        rerouting = on
        BleLink.shared.send(on ? "#y,1" : "#y,0")
    }

    private func setGpsWeak(_ w: Bool) {
        if w == gpsWeakSent { return }
        gpsWeakSent = w
        BleLink.shared.send(w ? "#x,1" : "#x,0")
        extraInfo = w ? "GPS 信号弱" : "GPS 信号恢复"
    }

    /// 导航画面上点了“换这条”：切到高德建议的更快路线
    @discardableResult
    func acceptSuggest() -> Bool {
        defer { clearSuggest() }
        guard let r = suggestRoute else { extraInfo = "更快路线已经失效"; return false }
        let id = (manager.naviRoutes ?? [:]).first { $0.value === r || $0.value.routeUID == r.routeUID }?.key
        guard let rid = id, manager.selectNaviRoute(withRouteID: rid.intValue) else {
            extraInfo = "没能切换路线"
            return false
        }
        extraInfo = "已换到更快的路线"
        return true
    }

    func clearSuggest() {
        suggestTimer?.invalidate(); suggestTimer = nil
        suggestRoute = nil
        if uiSuggestMin == 0 { return }
        uiSuggestMin = 0
        BleLink.shared.send("#h")
    }

    // MARK: - 巡航模式（iOS v0.3，和安卓 v4.7 一样）

    /// 开始巡航（不设目的地）：返回 nil = 成功，否则是出错原因
    func startCruise() -> String? {
        if navigating || WebMotorSession.shared.running { return "导航中不能开巡航，先退出导航" }
        if cruising { return nil }
        attach()
        arrival.cancel(arrival.generation)
        manager.stopNavi()
        invalidateArrival()
        arrival.beginCruise()
        installCallbacks()
        resetState()
        MapFeeder.shared.onNaviStart()
        manager.detectedMode = .cameraAndSpecialRoad          // 电子眼和特殊道路设施都提醒
        cruising = true
        BadgeBridge.shared.forceExitOnNavigation()
        RideRecorder.shared.start("巡航")
        cruiseIdle.start()
        cruiseRaw = "巡航已开始，等高德发来数据…"
        info = "巡航中"
        BleLink.shared.send("#z,1")
        LocationService.shared.setPrecise(true)               // 位置用手机定位（锁屏也继续）
        cruiseTick?.invalidate()
        cruiseTick = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in self?.onCruiseTick() }
        if let cruiseTick { RunLoop.main.add(cruiseTick, forMode: .common) }   // 0.16.2.220（L4）
        return nil
    }

    /// 结束巡航，圆屏回到首页
    func stopCruise() {
        if !cruising { return }
        endCruiseQuietly()
        resetState()
        BleLink.shared.send("C")
        info = "巡航已结束"
    }

    private func endCruiseQuietly() {
        if !cruising { return }
        arrival.cancel(arrival.generation)
        cruising = false
        RideRecorder.shared.finish()
        cruiseIdle.stop()
        MapFeeder.shared.onNaviEnd()
        cruiseTick?.invalidate(); cruiseTick = nil
        manager.detectedMode = .none
        LocationService.shared.setPrecise(false)
        BleLink.shared.send("#z,0")
    }

    /// 手机 GPS 实时硬件速度（km/h，仅接受新鲜 < 12s 且精度 <= 100m 的有效多普勒测速）。
    /// .200：恢复 .163/.167 的宽松门槛（.178 收紧到 age<5s / acc<=65m，
    /// 实测 iOS 节流到 4~6s 一帧 + acc≈18m 时直接判 nil → 车速恒 0）。
    static func phoneRawGpsKmh() -> Int? {
        guard let c = LocationService.shared.location,
              LocationService.hasValidDopplerSpeed(c),
              abs(c.timestamp.timeIntervalSinceNow) < 12 else { return nil }
        return Int((c.speed * 3.6).rounded())
    }

    /// 手机 GPS 位移推速兜底（仅接受新鲜 < 12s 的去漂移推速）。
    static func phoneDerivedGpsKmh() -> Int? {
        let derived = LocationService.shared.derivedSpeedKmh
        if derived >= 0 && Date().timeIntervalSince(LocationService.shared.derivedSpeedAt) < 12 {
            return derived
        }
        return nil
    }

    static func phoneGpsKmh() -> Int? {
        phoneRawGpsKmh() ?? phoneDerivedGpsKmh()
    }

    /// 0.16.2.220：拆出硬件多普勒与滑窗位移两档，高德/手机兜底按优先级选用。
    private static func freshPhoneDopplerKmh(maxAge: Double) -> Int? {
        let now = Date()
        guard let loc = LocationService.shared.location,
              abs(loc.timestamp.timeIntervalSince(now)) <= maxAge,
              LocationService.hasValidDopplerSpeed(loc) else { return nil }
        return Int((loc.speed * 3.6).rounded())
    }

    private static func freshPhoneDerivedKmh(maxAge: Double) -> Int? {
        let now = Date()
        guard let loc = LocationService.shared.location,
              abs(loc.timestamp.timeIntervalSince(now)) <= maxAge,
              now.timeIntervalSince(LocationService.shared.derivedSpeedAt) <= maxAge,
              let d = Self.phoneDerivedGpsKmh() else { return nil }
        return d
    }

    private static func freshPhoneSpeedKmh(maxAge: Double) -> Int? {
        freshPhoneDopplerKmh(maxAge: maxAge) ?? freshPhoneDerivedKmh(maxAge: maxAge)
    }

    /// 0.16.2.220：高德坐标滑动时间窗（3~6.5s），替代原单锚点位移推速。
    private var amapPosHistory: [(lat: Double, lng: Double, acc: Double, at: Date)] = []
    /// 0.16.2.218：最近一次强卫星定位（非网络辅助且精度 ≤50m）时间
    private var lastStrongFixAt = Date.distantPast
    private var lastGoodHeading: Double?
    private var phoneTrackPos: (lat: Double, lng: Double)?

    private func recordAmapPos(lat: Double, lng: Double, acc: Double, at now: Date) {
        let cutoff = now.addingTimeInterval(-8.5)
        amapPosHistory.removeAll { $0.at < cutoff }
        if amapPosHistory.isEmpty || now.timeIntervalSince(amapPosHistory.last!.at) >= 0.4 {
            amapPosHistory.append((lat, lng, acc, now))
            if amapPosHistory.count > 24 { amapPosHistory.removeFirst(amapPosHistory.count - 24) }
        }
    }

    private func amapWindowSpeedKmh(now: Date) -> Int? {
        guard let cur = amapPosHistory.last else { return nil }
        var best: (lat: Double, lng: Double, acc: Double, at: Date)?
        var bestErr = Double.greatestFiniteMagnitude
        for s in amapPosHistory {
            let dt = now.timeIntervalSince(s.at)
            guard dt >= 2.8 && dt <= 6.5 else { continue }
            let err = abs(dt - 4.0)
            if err < bestErr { bestErr = err; best = s }
        }
        guard let a = best else { return nil }
        let dt = now.timeIntervalSince(a.at)
        let d = Self.distM(a.lat, a.lng, cur.lat, cur.lng)
        let effAcc = max(cur.acc, a.acc)
        let floorM = max(3.5, min(16.0, effAcc * 0.28))
        if d < floorM { return dt >= 3.5 ? 0 : nil }
        guard d < 240 else { return nil }
        let inst = min(160.0, d / dt * 3.6)   // 审核 M4：位移推速上限 cap 160（.221 原 180）
        return speedKmhNow > 0 ? Int((inst * 0.55 + Double(speedKmhNow) * 0.45).rounded()) : Int(inst.rounded())
    }

    /// 0.16.2.220：按高德当前路段与段内剩余距离，在规划路线折线上插值出精确坐标与切线航向，
    /// 与手机 AMapNaviDriveView 的道路吸附 1:1 同步，弱星/高架网络定位下圆屏不再漂移或冻帧。
    private static func routePose(route r: AMapNaviRoute, step: Int, segmentRemain: Int) -> (lat: Double, lng: Double, bearing: Double)? {
        let segs = r.routeSegments
        guard step >= 0, step < segs.count else { return nil }
        let coords = segs[step].coordinates
        guard coords.count >= 2 else { return nil }
        let remain = Double(max(0, segmentRemain))
        var acc = 0.0
        for i in stride(from: coords.count - 1, through: 1, by: -1) {
            let a = coords[i - 1], b = coords[i]
            let aLat = Double(a.latitude), aLng = Double(a.longitude)
            let bLat = Double(b.latitude), bLng = Double(b.longitude)
            let segLen = distM(aLat, aLng, bLat, bLng)
            if acc + segLen >= remain {
                let frac = segLen > 0.01 ? max(0.0, min(1.0, (remain - acc) / segLen)) : 0.0
                let lat = bLat + (aLat - bLat) * frac
                let lng = bLng + (aLng - bLng) * frac
                var fwdLat = bLat, fwdLng = bLng
                var look = distM(lat, lng, bLat, bLng)
                var k = i
                while look < 15.0 && k + 1 < coords.count {
                    let p0 = coords[k], p1 = coords[k + 1]
                    look += distM(Double(p0.latitude), Double(p0.longitude), Double(p1.latitude), Double(p1.longitude))
                    fwdLat = Double(p1.latitude); fwdLng = Double(p1.longitude)
                    k += 1
                }
                let brg = distM(lat, lng, fwdLat, fwdLng) >= 0.5
                    ? bearingDeg(fromLat: lat, fromLng: lng, toLat: fwdLat, toLng: fwdLng)
                    : bearingDeg(fromLat: aLat, fromLng: aLng, toLat: bLat, toLng: bLng)
                return (lat, lng, brg)
            }
            acc += segLen
        }
        let first = coords[0]
        let fLat = Double(first.latitude), fLng = Double(first.longitude)
        var fwdLat = Double(coords[1].latitude), fwdLng = Double(coords[1].longitude)
        var look = distM(fLat, fLng, fwdLat, fwdLng)
        var k = 1
        while look < 15.0 && k + 1 < coords.count {
            let p0 = coords[k], p1 = coords[k + 1]
            look += distM(Double(p0.latitude), Double(p0.longitude), Double(p1.latitude), Double(p1.longitude))
            fwdLat = Double(p1.latitude); fwdLng = Double(p1.longitude)
            k += 1
        }
        return (fLat, fLng, bearingDeg(fromLat: fLat, fromLng: fLng, toLat: fwdLat, toLng: fwdLng))
    }
    private static func bearingDeg(fromLat: Double, fromLng: Double, toLat: Double, toLng: Double) -> Double {
        let dN = (toLat - fromLat) * 111_320.0
        let dE = (toLng - fromLng) * 111_320.0 * cos(fromLat * .pi / 180.0)
        var deg = atan2(dE, dN) * 180.0 / .pi
        if deg < 0 { deg += 360.0 }
        return deg
    }

    /// 0.16.2.206：仅当显式开启 enableExternalLocation 时才喂外部点；真实导航已交回高德内置定位引擎，这里直接返回。
    func feedExternalLocation(_ l: CLLocation) {
        guard manager.enableExternalLocation, navigating, !emulating, !cruising else { return }
        guard l.horizontalAccuracy >= 0, l.horizontalAccuracy <= 100 else { return }
        let speedMps: Double
        if LocationService.hasValidDopplerSpeed(l) {
            speedMps = max(0, l.speed)
        } else if let kmh = Self.phoneDerivedGpsKmh() {
            speedMps = Double(kmh) / 3.6
        } else {
            speedMps = max(0, speedMpsFallback())
        }
        let external: CLLocation
        if #available(iOS 13.4, *) {
            external = CLLocation(
                coordinate: l.coordinate,
                altitude: l.altitude,
                horizontalAccuracy: l.horizontalAccuracy,
                verticalAccuracy: l.verticalAccuracy,
                course: l.course,
                courseAccuracy: l.courseAccuracy,
                speed: speedMps,
                speedAccuracy: l.speedAccuracy >= 0 ? l.speedAccuracy : 2.0,
                timestamp: Date()
            )
        } else {
            external = CLLocation(
                coordinate: l.coordinate,
                altitude: l.altitude,
                horizontalAccuracy: l.horizontalAccuracy,
                verticalAccuracy: l.verticalAccuracy,
                course: l.course,
                speed: speedMps,
                timestamp: Date()
            )
        }
        manager.setExternalLocation(external, isAMapCoordinate: false)
    }

    private func speedMpsFallback() -> Double {
        if let infoSpd = naviInfoDerivedSpeedKmh() { return Double(infoSpd) / 3.6 }
        return 0
    }

    func onPhoneNavLocation(_ l: CLLocation) {
        guard navigating, !emulating, !cruising else { return }
        guard l.horizontalAccuracy >= 0, l.horizontalAccuracy <= 80 else { return }
        guard l.timestamp.timeIntervalSinceNow > -6 else { return }
        let now = Date()
        // 仅当高德 mnLocation 与 mnNaviInfo 路线同步都静默超过 3.0s 时，才由手机 GPS 接管。
        guard now.timeIntervalSince(max(lastLocAt, lastPosePushAt)) > 3.0 else { return }
        if let kmh = Self.freshPhoneSpeedKmh(maxAge: 5.0) ?? naviInfoDerivedSpeedKmh() {
            speedKmhNow = kmh
            speedMps = Double(kmh) / 3.6
            if uiSpeed != kmh { uiSpeed = kmh }
            let msg = "#v,\(kmh)"
            if msg != lastSpeedMsg { lastSpeedMsg = msg; BleLink.shared.send(msg) }
        }
        let g = MapGeo.wgsToGcj(l.coordinate.latitude, l.coordinate.longitude)
        let snappedRp: (lat: Double, lng: Double, bearing: Double, at: Date)? = {
            guard let rp = lastRoutePose, now.timeIntervalSince(rp.at) <= 6.0,
                  Self.distM(g.lat, g.lng, rp.lat, rp.lng) <= 120 else { return nil }
            return rp
        }()
        myLat = snappedRp?.lat ?? g.lat
        myLng = snappedRp?.lng ?? g.lng
        var courseOk = l.course >= 0
        if #available(iOS 13.4, *), courseOk {
            courseOk = l.courseAccuracy >= 0 && l.courseAccuracy <= 35
        }
        let brg: Double
        if courseOk {
            brg = l.course
            lastGoodHeading = brg
            cruiseHeading = brg
        } else if let rp = snappedRp {
            brg = rp.bearing
            lastGoodHeading = brg
            cruiseHeading = brg
        } else if LocationService.shared.derivedCourseDeg >= 0,
                  now.timeIntervalSince(LocationService.shared.derivedCourseAt) <= 5.0 {
            brg = LocationService.shared.derivedCourseDeg
            lastGoodHeading = brg
            cruiseHeading = brg
        } else if l.horizontalAccuracy <= 30, let prev = phoneTrackPos,
                  Self.distM(prev.lat, prev.lng, myLat, myLng) >= max(8.0, l.horizontalAccuracy * 0.5) {
            brg = Self.bearingDeg(fromLat: prev.lat, fromLng: prev.lng, toLat: myLat, toLng: myLng)
            lastGoodHeading = brg
            cruiseHeading = brg
            phoneTrackPos = (myLat, myLng)
        } else {
            brg = lastGoodHeading ?? cruiseHeading
        }
        if phoneTrackPos == nil && l.horizontalAccuracy <= 40 { phoneTrackPos = (myLat, myLng) }
        lastPosePushAt = now
        ShareGuide.shared.onLocation(myLat, myLng)
        MapFeeder.shared.onLocation(lat: myLat, lng: myLng, bearing: brg, kmh: speedKmhNow)
        gpsLog("📱手机GPS兜底\(snappedRp != nil ? "(路线吸附)" : "") spd=\(speedKmhNow) brg=\(Int(brg)) acc=\(Int(l.horizontalAccuracy))m")
    }

    /// 巡航时的手机定位（WGS-84）→ 小地图位置、车速、测速牌跟踪
    func onCruiseLocation(_ l: CLLocation) {
        if cruising { cruiseIdle.onFix(l) }
        if l.horizontalAccuracy < 0 || l.horizontalAccuracy > 100 { return }
        let g = MapGeo.wgsToGcj(l.coordinate.latitude, l.coordinate.longitude)
        myLat = g.lat; myLng = g.lng
        let kmh = Self.phoneRawGpsKmh() ?? Self.phoneDerivedGpsKmh() ?? 0   // protocol has no unknown; conservative stop
        speedKmhNow = kmh
        if uiSpeed != kmh { uiSpeed = kmh }
        if l.course >= 0 { cruiseHeading = l.course }
        notePoseAnchor(lat: g.lat, lng: g.lng, heading: cruiseHeading, kmh: kmh, at: Date())
        MapFeeder.shared.onLocation(lat: g.lat, lng: g.lng, bearing: cruiseHeading, kmh: kmh)
        let msg = "#v,\(kmh)"
        if msg != lastSpeedMsg { lastSpeedMsg = msg; BleLink.shared.send(msg) }
    }

    private func onCruiseTick() {
        pushPredictedPose()
        if cruiseIdle.shouldStop() { stopCruise(); info = "连续停车 10 分钟，巡航已自动结束"; return }
        trackCamera()
        let now = Date()
        let before = facPts.count
        facPts = facPts.filter { now.timeIntervalSince($0.value.at) <= 20 }
        var changed = facPts.count != before
        if let f = cruiseCamPts.first, now.timeIntervalSince(f.at) > 20 { cruiseCamPts = []; changed = true }
        if changed { pushCamMap() }
    }

    /// 巡航电子眼 / 道路设施：取出位置、类型、限速、距离，合并后发给圆屏
    fileprivate func onCruiseItems(_ items: [AMapNaviTrafficFacilityInfo], camerasOnly camCb: Bool, name: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        if items.isEmpty {
            if camCb { cruiseCamPts = [] } else { facPts = [:] }
            pushCamMap()
            cruiseRaw = "\(name)：0 个（\(f.string(from: Date()))）"
            return
        }
        let now = Date()
        var raw = ""
        var cams: [MapPt] = []
        var best: MapPt?, bestLat = 0.0, bestLng = 0.0
        if !camCb { facPts = [:] }
        for o in items {
            let type = o.boardcastType
            let spd = max(0, o.limitSpeed), dist = o.distance
            let asCam = camCb || FacTypes.isCamera(type)
            if raw.count < 260 { raw += "[\(asCam ? "眼" : FacTypes.name(type)) 类型\(type) \(spd > 0 ? "限速\(spd) " : "")\(dist)米] " }
            guard let c = o.coordinate, c.latitude != 0, dist <= 1000 else { continue }
            let lat = Double(c.latitude), lng = Double(c.longitude)
            guard let p = MapFeeder.shared.toFrame(lat, lng) else { continue }
            if asCam {
                let mp = MapPt(x: p.x, y: p.y, spd: spd, icon: FacTypes.camIcon(type, spd: spd), dist: dist, at: now)
                cams.append(mp)
                if spd > 0 && dist >= 0 && dist <= cameraRange && (best == nil || dist < best!.dist) { best = mp; bestLat = lat; bestLng = lng }
            } else {
                facPts["\(p.x / 5),\(p.y / 5),\(type)"] = MapPt(x: p.x, y: p.y, spd: 0, icon: FacTypes.icon(type), dist: dist, at: now)
            }
        }
        if camCb || !cams.isEmpty {
            cruiseCamPts = cams
            // 巡航中也显示测速牌（导航中由 updateCameraInfos 负责）
            if let b = best {
                lastCamAt = Date()
                if b.spd != camLimit || camLat != bestLat || camLng != bestLng { camMinDist = Int.max }
                camLimit = b.spd; camLat = bestLat; camLng = bestLng
                updateCamDist(b.dist)
            }
        }
        cruiseRaw = "\(name)：\(items.count) 个 \(raw)（\(f.string(from: Date()))）"
        pushCamMap()
    }
}

/// 道路设施类型（高德 iOS SDK 的 boardcastType）→ 圆屏图标（16~25，和固件 CAM_ICONS 一致）：
///   16 急弯  17 学校  18 事故多发  19 注意行人  20 陡坡  21 村庄  22 窄桥  23 落石  24 隧道  25 注意（其他）
/// 摄像头类的设施按电子眼画：2 测速 1 监控 3 闯红灯 4 违章拍照 5 公交道 6 应急车道 7 非机动车道
enum FacTypes {
    private static let cams: [Int: Int] = [4: 2, 5: 4, 28: 1, 29: 5, 92: 3, 93: 6, 94: 7]
    static func isCamera(_ t: Int) -> Bool { cams[t] != nil }
    static func camIcon(_ t: Int, spd: Int) -> Int { spd > 0 ? 2 : (cams[t] ?? 0) }
    static func icon(_ t: Int) -> Int {
        switch t {
        case 22, 23, 24, 25: return 16          // 向左 / 向右急弯、反向弯路、连续弯路
        case 18: return 17                      // 学校
        case 14, 53: return 18                  // 事故易发、事故多发
        case 47, 48: return 20                  // 上 / 下陡坡
        case 16: return 21                      // 村庄
        case 38: return 22                      // 窄桥
        case 13, 42: return 23                  // 左侧 / 右侧落石
        case 58: return 24                      // 隧道
        default: return 25
        }
    }
    private static let ZH = ["急弯", "学校", "事故多发", "注意行人", "陡坡", "村庄", "窄桥", "落石", "隧道", "注意"]
    static func name(_ t: Int) -> String { ZH[icon(t) - 16] }
}

// MARK: - 高德回调
// 这些回调都写明了 Objective-C 方法名（@objc(...)），高德按这个名字找到并调用。
// 注意这里故意不写 “: AMapNaviDriveManagerDelegate” —— 写了的话 Swift 会要求方法名和 SDK 的 Swift 名字一字不差，
// 否则报 “Objective-C method ... provided by method ...” 冲突。协议在 NaviSessionCallbacks 中登记，
// 由带有会话编号的代理在主线程检查后转发；这里不再直接注册成 SDK 代理。

extension NaviBridge {

    /// 仅在最近一个真实更新内使用；路段变化、停车、越界和超时在产生时已经排除。
    private func naviInfoDerivedSpeedKmh() -> Int? {
        guard let speedMps = naviInfoSpeedMps,
              Date().timeIntervalSince(naviInfoSpeedAt) < 5.0 else { return nil }
        return Int((speedMps * 3.6).rounded())
    }

    // 路线规划成功（老版本 / 新版本 SDK 各一个名字）；导航中偏航重算成功也会走这里
    @objc(driveManagerOnCalculateRouteSuccess:)
    func mnRouteSuccessOld(_ m: AMapNaviDriveManager) { routeDone() }
    @objc(driveManager:onCalculateRouteSuccessWithType:)
    func mnRouteSuccessNew(_ m: AMapNaviDriveManager, type: Int) { routeDone() }

    private func routeDone() {
        // 0.16.2.220（审核 L1）：去重改代际判定。旧版 0.5s 时间窗会吞掉
        // 恰在窗内成功的偏航重算。规则：同一 planSeq 且非导航中、且已处理过
        // 本次规划结果时才算新旧回调重复；导航中（重算）每次都处理，
        // 但 0.15s 内的紧邻重复回调仍合并（新旧两种回调是同帧连发）。
        let now = Date()
        if navigating {
            if now.timeIntervalSince(lastRouteDoneAt) < 0.15 { return }
        } else if lastRouteDoneSeq == planSeq, !calculating, routeReady {
            return
        }
        lastRouteDoneAt = now
        lastRouteDoneSeq = planSeq
        if navigating {                              // 导航中的重新规划（偏航、拥堵、按分享路线回去）
            setRerouting(false)
            ShareGuide.shared.onCalcDone(ok: true)
            return
        }
        if !calculating && routeReady { return }     // 新旧两种回调可能都来一次，只处理第一次
        if destLat.isNaN { return }                  // 规划途中点了“换目的地”：结果不要了
        calculating = false
        routeReady = true
        planFailed = false
        let routes = manager.naviRoutes ?? [:]
        let ids = (manager.naviRouteIDs ?? []).map { $0.intValue }.filter { routes[NSNumber(value: $0)] != nil }
        var opts: [RouteOption] = []
        for (i, id) in (ids.isEmpty ? [manager.naviRouteID] : ids).prefix(3).enumerated() {
            guard let r = routes[NSNumber(value: id)] ?? (id == manager.naviRouteID ? manager.naviRoute : nil) else { continue }
            let label = r.routeLabels?.first(where: { !$0.content.isEmpty })?.content ?? (i == 0 ? "推荐" : "方案\(i + 1)")
            opts.append(RouteOption(id: id, label: label, timeS: r.routeTime, length: r.routeLength,
                                    lights: r.routeTrafficLightCount, toll: r.routeTollCost,
                                    coords: r.routeCoordinates.map { CLLocationCoordinate2D(latitude: Double($0.latitude), longitude: Double($0.longitude)) }))
        }
        routeOptions = opts
        info = opts.count > 1 ? "规划好了 \(opts.count) 条路线，点卡片选一条" : "路线规划好了"
        if let f = opts.first { select(routeID: f.id) }
    }

    @objc(driveManager:onCalculateRouteFailure:)
    func mnRouteFail(_ m: AMapNaviDriveManager, error: NSError?) {
        if navigating {
            setRerouting(false)
            extraInfo = "重新规划失败：\(error?.localizedDescription ?? "未知原因")"
            ShareGuide.shared.onCalcDone(ok: false)
            return
        }
        calculating = false
        routeReady = false
        planFailed = true
        info = "路线规划失败：\(error?.localizedDescription ?? "未知原因")（\(error?.code ?? 0)）"
    }

    // 播报文字 → 我们自己念（压低音乐）
    @objc(driveManager:playNaviSoundString:soundStringType:)
    func mnSound(_ m: AMapNaviDriveManager, text: String?, type: Int) {
        if let t = text { Speech.shared.speak(t) }
    }

    @objc(driveManagerIsNaviSoundPlaying:)
    func mnSoundPlaying(_ m: AMapNaviDriveManager) -> Bool { Speech.shared.isSpeaking }

    @objc(driveManagerOnArrivedDestination:)
    func mnArrived(_ m: AMapNaviDriveManager) { finish("A,0", "已到达目的地", event: .destination) }

    @objc(driveManagerDidEndEmulatorNavi:)
    func mnEmuEnd(_ m: AMapNaviDriveManager) { finish("A,0", "模拟导航结束", event: .emulator) }

    @objc(driveManagerNeedRecalculateRouteForYaw:)
    func mnYaw(_ m: AMapNaviDriveManager) { setRerouting(true); ShareGuide.shared.onYaw() }

    @objc(driveManagerNeedRecalculateRouteForTrafficJam:)
    func mnJam(_ m: AMapNaviDriveManager) { setRerouting(true) }

    // GPS 信号强弱：2 = 弱
    @objc(driveManager:updateGPSSignalStrength:)
    func mnGps(_ m: AMapNaviDriveManager, strength: Int) { setGpsWeak(strength == 2) }

    // 高德发现更快的路线
    @objc(driveManager:onSuggestChangeMainNaviRoute:)
    func mnSuggest(_ m: AMapNaviDriveManager, info s: AMapNaviSuggestChangeMainNaviRouteInfo?) {
        guard let s = s, let r = s.backupRoute else { return }
        let min = max(1, (s.savingTime + 30) / 60)
        suggestRoute = r
        uiSuggestMin = min
        BleLink.shared.send("#h,\(min)")
        extraInfo = "发现更快路线，能省约 \(min) 分钟"
        suggestTimer?.invalidate()
        suggestTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in self?.clearSuggest() }
    }

    // 每秒一次的导航信息
    @objc(driveManager:updateNaviInfo:)
    func mnNaviInfo(_ m: AMapNaviDriveManager, info n: AMapNaviInfo?) {
        guard arrival.acceptsGuidance(arrival.generation), let n = n else { return }
        let icon = n.iconType.rawValue
        let dir = NaviBridge.iconToDir(icon)
        let step = n.currentSegmentIndex
        curSeg = step
        curDir = dir
        // 路线变化（新规划、偏航重算）时把整条路线连同红绿灯发给小地图
        if let r = manager.naviRoute {
            let rk = "\(manager.naviRouteID):\(r.routeUID):\(r.routeLength)"
            if rk != lastRouteKey {
                let coords = r.routeCoordinates.map { (lat: Double($0.latitude), lng: Double($0.longitude)) }
                let wasEmpty = lastRouteKey.isEmpty
                if MapFeeder.shared.onRoute(key: rk, coords: coords, lights: routeLights(r)) {
                    lastRouteKey = rk
                    pushTraffic(nil)                        // 新路线：路况也重新发
                    if !wasEmpty {
                        // 0.16.2.221：已移除腾讯静默读秒，偏航重算仅更新高德路线
                    }
                }
            }
            let ak = "\(rk):\(step):\(icon)"
            if ak != angleKey { angleKey = ak; curAngle = turnAngle(step: step, icon: icon, dir: dir) }
            updateRouteFacilities(r, key: rk, remain: n.routeRemainDistance)
        }
        if uiRemainM != n.routeRemainDistance { uiRemainM = n.routeRemainDistance }
        if uiRemainS != n.routeRemainTime { uiRemainS = n.routeRemainTime }

        let rawSegmentDist = max(0, n.segmentRemainDistance)
        let infoAt = Date()
        // 0.16.2.220：1) 按高德路线段 + 剩余距离插值出与手机 AMapNaviDriveView 同步的道路吸附位姿；
        // 2) 用同一条路线上的 4s 滑动进度窗口算稳态车速（免疫横向 GPS 抖动，换路/偏航自动重置不跳变）。
        if let r = manager.naviRoute {
            let rk = "\(manager.naviRouteID):\(r.routeUID):\(r.routeLength)"
            if let rp = Self.routePose(route: r, step: step, segmentRemain: rawSegmentDist) {
                lastRoutePose = (rp.lat, rp.lng, rp.bearing, infoAt)
            }
            if rk != routeProgKey {
                routeProgKey = rk
                routeProgSamples.removeAll()
                naviInfoSpeedMps = nil
                naviInfoSmoothedSpeedMps = 0
            }
            let progM = Double(max(0, r.routeLength - max(0, n.routeRemainDistance)))
            if let last = routeProgSamples.last, progM < last.progressM - 25 {
                routeProgSamples.removeAll()
                naviInfoSmoothedSpeedMps = 0
            }
            let cutoff = infoAt.addingTimeInterval(-8.5)
            routeProgSamples.removeAll { $0.at < cutoff }
            if routeProgSamples.isEmpty || infoAt.timeIntervalSince(routeProgSamples.last!.at) >= 0.4 {
                routeProgSamples.append((progM, infoAt))
                if routeProgSamples.count > 24 { routeProgSamples.removeFirst(routeProgSamples.count - 24) }
            }
            var anchor: (progressM: Double, at: Date)?
            var bestErr = Double.greatestFiniteMagnitude
            for s in routeProgSamples {
                let dt = infoAt.timeIntervalSince(s.at)
                guard dt >= 3.0 && dt <= 6.5 else { continue }
                let err = abs(dt - 4.0)
                if err < bestErr { bestErr = err; anchor = s }
            }
            if anchor == nil {
                for s in routeProgSamples {
                    let dt = infoAt.timeIntervalSince(s.at)
                    guard dt >= 1.5 && dt < 3.0 else { continue }
                    let err = abs(dt - 2.5)
                    if err < bestErr { bestErr = err; anchor = s }
                }
            }
            if let a = anchor {
                let dt = infoAt.timeIntervalSince(a.at)
                let deltaM = progM - a.progressM
                if deltaM <= 2.5 {
                    if dt >= 3.0 {
                        naviInfoSmoothedSpeedMps = 0
                        naviInfoSpeedMps = 0
                        naviInfoSpeedAt = infoAt
                    }
                } else {
                    let vMps = deltaM / dt
                    if vMps > 0 && vMps <= 55.0 {
                        naviInfoSmoothedSpeedMps = naviInfoSmoothedSpeedMps > 0.3
                            ? (vMps * 0.55 + naviInfoSmoothedSpeedMps * 0.45) : vMps
                        naviInfoSpeedMps = naviInfoSmoothedSpeedMps
                        naviInfoSpeedAt = infoAt
                    }
                }
            }
            // 若 mnLocation 断流 > 2.5s（如高架/隧道网络定位期），直接用高德路线插值位姿 + 路线滑窗车速驱动圆屏，
            // 保证圆屏小地图与手机 AMapNaviDriveView 持续同步，不再冻屏或偏出马路。
            if !emulating && !cruising && infoAt.timeIntervalSince(lastLocAt) > 2.5,
               let rp = lastRoutePose {
                let sourcedKmh = Self.freshPhoneDopplerKmh(maxAge: 3.5)
                    ?? naviInfoDerivedSpeedKmh()
                    ?? Self.freshPhoneDerivedKmh(maxAge: 5.0)
                let fallbackKmh: Int
                if let sourcedKmh {
                    fallbackKmh = sourcedKmh
                } else if infoAt.timeIntervalSince(lastLocAt) > 3 {
                    // 审核 M3 移植：无任何新鲜车速源且 mnLocation 断流 >3s 时清速 +
                    // 弱信号，不再无限复用 speedKmhNow 把圆屏车速冻结在最后值。
                    fallbackKmh = 0
                    setGpsWeak(true)
                } else {
                    fallbackKmh = speedKmhNow
                }
                speedKmhNow = max(0, fallbackKmh)
                speedMps = Double(speedKmhNow) / 3.6
                if uiSpeed != speedKmhNow { uiSpeed = speedKmhNow }
                let msg = "#v,\(speedKmhNow)"
                if msg != lastSpeedMsg { lastSpeedMsg = msg; BleLink.shared.send(msg) }
                myLat = rp.lat; myLng = rp.lng
                lastGoodHeading = rp.bearing; cruiseHeading = rp.bearing
                lastPosePushAt = infoAt
                ShareGuide.shared.onLocation(myLat, myLng)
                MapFeeder.shared.onLocation(lat: myLat, lng: myLng, bearing: rp.bearing, kmh: speedKmhNow)
                gpsLog("高德路线同步 spd=\(speedKmhNow)km/h(路线滑窗) hdg=\(Int(rp.bearing)) 坐标=\(String(format: "%.5f,%.5f", myLat, myLng))")
            }
        }
        naviInfoPrevStep = step
        naviInfoPrevRawDist = rawSegmentDist
        naviInfoPrevAt = infoAt

        baseDist = rawSegmentDist
        baseAt = infoAt
        // 审核 L2（移植注）：mnNaviInfo 常规帧不直接写车速/发 #v，里程差分只喂
        // naviInfoSpeedMps 供各兜底链取用（路线滑窗，上限 150）；仅 mnLocation
        // 断流 >2.5s 的路线同步兜底（上方）才由 mnNaviInfo 发 #v，且无新鲜
        // 车速源超过 3s 时按审核 M3 清速，不冻结最后值。
        pushNav(dir, max(0, Int((Double(rawSegmentDist) - speedMps * leadS()).rounded())), real: true)
        updateTexts(dir: dir, curRoad: n.currentRoadName ?? "", nextRoad: n.nextRoadName ?? "",
                    remainM: n.routeRemainDistance, remainS: n.routeRemainTime, lights: n.routeRemainTrafficLightCount)
        lightBase = nextLightDist(step: step, curLink: n.currentLinkIndex, stepRemain: n.segmentRemainDistance) ?? -1
        lightAt = Date()
        pushLight(lightBase)
        pushElevated(n.currentRoadName ?? "")
        setRerouting(false)                             // 有新的导航信息 = 重新规划好了
        info = "图标 \(icon) → \(dir)（角度 \(curAngle.map(String.init) ?? "无")），还有 \(n.segmentRemainDistance) 米" +
            (lightBase >= 0 ? "，红绿灯 \(lightBase) 米" : "")
    }

    // 位置和车速 → 圆屏车速、小地图位置
    @objc(driveManager:updateNaviLocation:)
    func mnLocation(_ m: AMapNaviDriveManager, location l: AMapNaviLocation?) {
        guard arrival.acceptsCallbacks(arrival.generation), let l = l, !cruising else {
            gpsLog("❌丢帧 state=\(arrival.state) gen=\(arrival.generation) cruising=\(cruising) 有帧=\(l != nil)")
            return
        }
        guard let c = l.coordinate, !(c.latitude == 0 && c.longitude == 0) else { return }
        // 0.16.2.220：不再因 isNetworkNavi 或 acc>50m 整帧丢弃高德定位（原 .219 实测导致长达 26 分钟断流）；
        // 强星/道路匹配直接采用，弱星/网络点若在规划路线 180m 内则吸附到高德路线插值位姿（与手机 AMapNaviDriveView 同步）。
        let now = Date()
        let acc = l.accuracy
        let rawLat = Double(c.latitude), rawLng = Double(c.longitude)
        let strongSat = !l.isNetworkNavi && acc > 0 && acc <= 50
        let matched = l.isMatchNaviPath
        let matchTag = matched ? "道路" : "偏离"
        let netTag = l.isNetworkNavi ? "网络" : "卫星"
        if strongSat { setGpsWeak(false) }   // 审核 M3：强定位恢复即清弱信号标记
        var useLat = rawLat
        var useLng = rawLng
        var snappedToRoute = false
        if !emulating && !strongSat && !matched {
            if let rp = lastRoutePose, now.timeIntervalSince(rp.at) <= 4.5,
               Self.distM(rawLat, rawLng, rp.lat, rp.lng) <= 180 {
                useLat = rp.lat
                useLng = rp.lng
                snappedToRoute = true
            } else if acc < 0 || acc > 200 {
                gpsLog("高德异常精度忽略 acc=\(Int(acc))m \(matchTag)/\(netTag)")
                // 审核 M3 移植到 .221：高德帧不可用（异常精度且吸附不上路线）+
                // 手机 GPS 也接不上超过 3s 时主动发 #v,0 + 弱信号，圆屏车速
                // 不冻结在最后值。弱帧能吸附/可用时走 .221 滑窗链，不在这里清。
                let phoneFresh = LocationService.shared.location.map { abs($0.timestamp.timeIntervalSince(now)) <= 3.0 } ?? false
                if navigating, !emulating, !phoneFresh, now.timeIntervalSince(lastLocAt) > 3 {
                    speedKmhNow = 0; speedMps = 0; uiSpeed = 0
                    if lastSpeedMsg != "#v,0" { lastSpeedMsg = "#v,0"; BleLink.shared.send("#v,0") }
                    setGpsWeak(true)
                }
                return
            }
        }

        let posAccForSpeed: Double = (matched || snappedToRoute) ? 6.0 : max(5.0, acc)
        if emulating || strongSat || matched || snappedToRoute || (acc > 0 && acc <= 65) {
            recordAmapPos(lat: useLat, lng: useLng, acc: posAccForSpeed, at: now)
        }

        let kmh: Int
        let via: String
        if emulating {
            kmh = emuPaused ? 0 : max(0, l.speed)
            via = "模拟"
        } else if l.speed > 0 {
            kmh = l.speed
            via = "原生"
        } else if let raw = Self.freshPhoneDopplerKmh(maxAge: 3.5) {
            kmh = raw
            via = "手机多普勒"
        } else if let infoSpd = naviInfoDerivedSpeedKmh() {
            kmh = min(150, infoSpd)
            via = "路线滑窗"
        } else if let winSpd = amapWindowSpeedKmh(now: now) {
            kmh = winSpd
            via = "高德滑窗"
        } else if let phWin = Self.freshPhoneDerivedKmh(maxAge: 5.0) {
            kmh = phWin
            via = "手机滑窗"
        } else {
            kmh = 0
            via = "静止"
        }

        if strongSat { lastStrongFixAt = now }
        let effHeading: Double
        if (strongSat || matched) && l.heading >= 0 {
            effHeading = l.heading
        } else if snappedToRoute, let rp = lastRoutePose {
            effHeading = rp.bearing
        } else if l.heading >= 0 {
            effHeading = l.heading
        } else if let rp = lastRoutePose, now.timeIntervalSince(rp.at) <= 4.5 {
            effHeading = rp.bearing
        } else if LocationService.shared.derivedCourseDeg >= 0,
                  now.timeIntervalSince(LocationService.shared.derivedCourseAt) <= 5.0 {
            effHeading = LocationService.shared.derivedCourseDeg
        } else {
            effHeading = lastGoodHeading ?? cruiseHeading
        }
        lastGoodHeading = effHeading
        cruiseHeading = effHeading

        let coord = String(format: "%.5f,%.5f", useLat, useLng)
        let spdTag = (l.speed <= 0 && kmh > 0) ? "\(l.speed)→\(kmh)km/h(\(via))" : "\(kmh)km/h(\(via))"
        let modeTag = snappedToRoute ? "高德吸附" : "高德原生"
        gpsLog("\(modeTag) spd=\(spdTag) hdg=\(Int(effHeading)) acc=\(Int(acc))m \(matchTag)/\(netTag) sig=\(m.gpsSignalStrength.rawValue) 坐标=\(coord)")
        lastLocAt = now
        lastPosePushAt = now
        speedKmhNow = kmh
        speedMps = emuPaused ? 0 : Double(kmh) / 3.6
        if uiSpeed != kmh { uiSpeed = kmh }
        let msg = "#v,\(kmh)"
        if msg != lastSpeedMsg { lastSpeedMsg = msg; BleLink.shared.send(msg) }
        myLat = useLat; myLng = useLng
        if let p = tripPosition { let d = Self.distM(p.lat, p.lng, myLat, myLng); if d < 300 { tripMeters += d } }
        tripPosition = (myLat, myLng); tripMaxKmh = max(tripMaxKmh, kmh)
        if !emulating && navigating {
            let recLoc = CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: myLat, longitude: myLng),
                altitude: l.altitude,
                horizontalAccuracy: max(1, acc),
                verticalAccuracy: -1,
                course: effHeading,
                speed: Double(kmh) / 3.6,
                timestamp: l.timestamp ?? Date()
            )
            RideRecorder.shared.fix(recLoc)
        }
        ShareGuide.shared.onLocation(myLat, myLng)
        notePoseAnchor(lat: myLat, lng: myLng, heading: effHeading, kmh: kmh, at: now)
        MapFeeder.shared.onLocation(lat: myLat, lng: myLng, bearing: effHeading, kmh: kmh)
    }

    /// 0.16.2.266 记录位姿锚点并估计航向角速度（转向时车标跟随的关键量）。
    private func notePoseAnchor(lat: Double, lng: Double, heading: Double, kmh: Int, at: Date) {
        if let prev = poseAnchor {
            let dt = at.timeIntervalSince(prev.at)
            if dt >= 0.3, dt <= 2.0, kmh >= 5 {
                var d = heading - prev.heading
                while d > 180 { d -= 360 }
                while d <= -180 { d += 360 }
                let inst = max(-45.0, min(45.0, d / dt))
                yawRateDegS = yawRateDegS * 0.5 + inst * 0.5
            } else if kmh < 5 {
                yawRateDegS = 0
            }
        }
        poseAnchor = (lat, lng, heading, kmh, at)
    }

    /// 0.16.2.266 tick 5Hz 航向/位置外推：定位帧间隙内持续发 #p，
    /// 转弯时车标航向按角速度提前转，不再等下一帧定位（卫星图低帧率下尤其明显）。
    /// 外推上限 1.5s / 累计转角 40°，超限停发等真定位，防 GPS 断流时车标乱转。
    private func pushPredictedPose() {
        guard (navigating || cruising), !emulating, let a = poseAnchor, a.kmh >= 4 else { return }
        let age = Date().timeIntervalSince(a.at)
        guard age >= 0.15, age <= 1.5 else { return }
        let turn = max(-40.0, min(40.0, yawRateDegS * age))
        let heading = a.heading + turn
        let distM = Double(a.kmh) / 3.6 * age
        let midRad = (a.heading + turn / 2) * Double.pi / 180
        let dLat = distM * cos(midRad) / 111_320.0
        let dLng = distM * sin(midRad) / (111_320.0 * max(0.2, cos(a.lat * Double.pi / 180)))
        MapFeeder.shared.sendPoseOnly(lat: a.lat + dLat, lng: a.lng + dLng,
                                      bearing: heading, kmh: a.kmh)
    }

    // 电子眼：测速牌取按车速提前范围内最近的一个有限速的；前方 1 公里内的都画在小地图上
    @objc(driveManager:updateCameraInfos:)
    func mnCameras(_ m: AMapNaviDriveManager, cams: [AMapNaviCameraInfo]?) {
        let list = cams ?? []
        var best: AMapNaviCameraInfo?
        var raw = ""
        var pts: [MapPt] = []
        for c in list {
            let t = c.cameraType.rawValue
            if raw.count < 240 {
                let name = NaviBridge.CAM_NAMES[safe: NaviBridge.camIcon(t)] ?? "电子眼"
                raw += "[类型\(t)(\(name)) 限速\(c.cameraSpeed) \(c.distance)米] "
            }
            if c.cameraSpeed > 0 && c.distance >= 0 && c.distance <= cameraRange && (best == nil || c.distance < best!.distance) { best = c }
            if c.distance >= 0 && c.distance <= 1000, let p = c.coordinate,
               let fp = MapFeeder.shared.toFrame(Double(p.latitude), Double(p.longitude)) {
                pts.append(MapPt(x: fp.x, y: fp.y, spd: max(0, c.cameraSpeed), icon: NaviBridge.camIcon(t), dist: c.distance))
            }
        }
        camPts = pts
        pushCamMap()
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        camRaw = "\(list.count) 个：\(raw)（\(f.string(from: Date()))）"
        lastCamAt = Date()
        if let b = best, let p = b.coordinate {
            // 新的（或同一个）测速点：开始跟踪
            let lat = Double(p.latitude), lng = Double(p.longitude)
            if b.cameraSpeed != camLimit || lat != camLat || lng != camLng { camMinDist = Int.max }   // 换了一个测速点
            camLimit = b.cameraSpeed; camLat = lat; camLng = lng
            updateCamDist(b.distance)
        } else if list.isEmpty {
            clearCamera()      // 高德明确告诉我们前方没有电子眼
        }
        // 列表里有电子眼但都不在提醒范围内 / 没有限速：保持当前正在跟踪的那个（如果有）
    }

    // 车道
    @objc(driveManager:showLaneBackInfo:laneSelectInfo:)
    func mnLaneShow(_ m: AMapNaviDriveManager, back: String?, select: String?) {
        onLanes(back: back ?? "", select: select ?? "")
    }

    @objc(driveManagerHideLaneInfo:)
    func mnLaneHide(_ m: AMapNaviDriveManager) {
        if lastLaneMsg != "#j" { lastLaneMsg = "#j"; BleLink.shared.send("#j") }
    }

    // 巡航：道路设施（可能也带摄像头）、前方电子眼、巡航信息
    @objc(driveManager:updateTrafficFacilities:)
    func mnFacilities(_ m: AMapNaviDriveManager, list: [AMapNaviTrafficFacilityInfo]?) {
        if cruising { onCruiseItems(list ?? [], camerasOnly: false, name: "道路设施") }
    }

    @objc(driveManager:updateCruiseElecCameraInfos:)
    func mnCruiseCams(_ m: AMapNaviDriveManager, list: [AMapNaviTrafficFacilityInfo]?) {
        if cruising { onCruiseItems(list ?? [], camerasOnly: true, name: "电子眼") }
    }

    @objc(driveManager:updateCruiseInfo:)
    func mnCruiseInfo(_ m: AMapNaviDriveManager, info c: AMapNaviCruiseInfo?) {
        guard cruising, let c = c else { return }
        info = "巡航中：已走 \(NaviBridge.distText(c.cruisingDriveDistance))，\(NaviBridge.durText(c.cruisingDriveTime))"
    }

    // 路况光柱更新
    @objc(driveManager:updateTrafficStatus:)
    func mnTraffic(_ m: AMapNaviDriveManager, status: [AMapNaviTrafficStatus]?) {
        if navigating { pushTraffic(status) }
    }

    // MARK: - iOS 0.16.2.22 路口放大图（先做“能不能拿到、长什么样”的验证）

    /// 高德 data representative 的路口放大图回调（宽:高 = 25:16，SDK 已渲染好的位图）。
    /// 10.0.2 起：如果在自定义 View 里把 showCrossImage 设成 YES，这里拿到的就是 nil，必须留日志。
    @objc(driveManager:showCrossImage:)
    func mnCrossShow(_ m: AMapNaviDriveManager, image: UIImage?) {
        guard let image = image else {
            crossDebug = "showCrossImage 回调了但 image 为 nil（检查是否有 View 把 showCrossImage 设成 YES）"
            print("[Cross] nil image")
            return
        }
        crossSeq += 1
        crossImage = image
        let seq = crossSeq
        // musicA.29：主线程只留「拿图 + 立刻下发」。
        // 原来 pngData() 和透明检测都在导航回调的主线程里做，一张千像素级的路口图转 PNG
        // 要几十到几百毫秒，这段时间 BLE 的 pump() 也停着 —— 等于路口图自己把自己推迟了半秒。
        // 这些都是调试用途（存 Caches 给人看），全部挪到后台。
        DispatchQueue.global(qos: .utility).async {
            let pxW = Int((image.size.width * image.scale).rounded())
            let pxH = Int((image.size.height * image.scale).rounded())
            let png = image.pngData()
            let ratio = pxH > 0 ? Double(pxW) / Double(pxH) : 0
            let alpha = Self.hasAlpha(image)
            Self.saveCross(png, index: seq)
            let text = String(format: "#%d %d×%dpx 比例%.3f %@ PNG %dKB",
                              seq, pxW, pxH, ratio, alpha ? "含透明" : "无透明",
                              (png?.count ?? 0) / 1024)
            DispatchQueue.main.async { [weak self] in
                self?.crossDebug = text
                print("[Cross] " + text)
            }
        }
        // musicA.26：转成圆屏能贴的 5 色索引图并发过去（按昼夜配色，后台量化，回主线程发）
        let verdict = CrossImageSender.send(image)
        if verdict != "路口图处理中" { crossDebug += " | " + verdict }
    }

    @objc(driveManagerHideCrossImage:)
    func mnCrossHide(_ m: AMapNaviDriveManager) {
        crossImage = nil
        CrossImageSender.hide()          // 通过路口 → 圆屏退回小地图
    }

    /// 重新打开「路口放大图」开关时，把手上还留着的那张补发一次
    func repushCross() {
        guard let img = crossImage else { return }
        CrossImageSender.send(img)
    }

    /// 真实灯态回调：SDK 二进制里的 selector 是 driveManager:updateSignalLights:，
    /// 参数是 AMapNaviSignalLight 数组（不是之前猜的 updateTrafficLights）。
    /// 最小验证：收到就把对象全部字段（KVC + Mirror）落盘并显示在调试卡，确认有没有倒计时。
    @objc(driveManager:updateSignalLights:)
    func mnSignalLights(_ m: AMapNaviDriveManager, lights: NSArray?) {
        let ts = DateFormatter(); ts.dateFormat = "HH:mm:ss"
        let count = lights?.count ?? 0
        var lines: [String] = ["[\(ts.string(from: Date()))] callback count=\(count)"]
        if let lights = lights {
            for (idx, obj) in lights.enumerated() {
                var fields: [String] = []
                // KVC 优先：OC 属性（countDown/lightStatus/remainTime 等）走这里
                let mirror = Mirror(reflecting: obj)
                let names = mirror.children.compactMap { $0.label } + ["countDown", "lightStatus", "remainTime",
                    "status", "lightType", "distance", "dist", "remainDistance", "trafficLightStatus",
                    "signalStatus", "countdown", "roadName", "id", "lightId"]
                for name in Array(Set(names)).sorted() {
                    var val: Any?
                    if let v = mirror.children.first(where: { $0.label == name })?.value { val = v }
                    else { val = (obj as AnyObject).value(forKey: name) }
                    if let v = val { fields.append("\(name)=\(v)") }
                }
                lines.append("  [\(idx)] \(type(of: obj)): \(fields.joined(separator: ","))")
            }
        }
        let text = lines.joined(separator: "\n")
        crossDebug = "灯态 \(count)条 " + (lines.dropFirst().first ?? "")
        print("[SignalLight] " + text)
        appendSignalProbe(text)
    }

    /// 追加写 signal-probe.txt（观测回调时间序列；失败不影响导航）
    private func appendSignalProbe(_ text: String) {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let f = base.appendingPathComponent("signal-probe.txt")
        let stamp = "--- \(text) ---\n"
        if let old = try? String(contentsOf: f, encoding: .utf8) {
            try? (old + stamp).write(to: f, atomically: true, encoding: .utf8)
        } else {
            try? stamp.write(to: f, atomically: true, encoding: .utf8)
        }
    }

    private static func hasAlpha(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return false }
        switch cg.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly: return true
        default: return false
        }
    }

    /// 存到 Caches/cross-captures/（个人测试用：拿真图看质量和比例），只留最近 12 张
    private static func saveCross(_ png: Data?, index: Int) {
        guard let png = png,
              let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let dir = base.appendingPathComponent("cross-captures", isDirectory: true)
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? png.write(to: dir.appendingPathComponent(String(format: "cross-%03d.png", index % 1000)))
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
            let pngs = files.filter { $0.pathExtension.lowercased() == "png" }.sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a < b
            }
            for old in pngs.dropLast(12) { try? FileManager.default.removeItem(at: old) }
        }
    }

    /// 开机/开导航时探一次：SDK 里到底有没有灯态类、data representative 里有没有灯态方法。
    /// 结论写进 apiProbe（调试卡里能看到），同时落盘 Caches/signal-probe.txt。
    func probeSignalAPI() {
        guard !probedSignalAPI else { return }
        probedSignalAPI = true
        var out: [String] = []
        for name in ["AMapNaviTrafficLight", "AMapNaviTrafficLightInfo", "AMapNaviSignalLight", "AMapNaviCross"] {
            guard let cls = NSClassFromString(name) else { out.append("\(name)×"); continue }
            var count: UInt32 = 0
            if let list = class_copyPropertyList(cls, &count), count > 0 {
                let props = (0..<Int(count)).map { String(cString: property_getName(list[$0])) }
                free(list)
                out.append("\(name)[\(props.joined(separator: ","))]")
            } else {
                out.append("\(name)[无属性]")
            }
        }
        if let proto = objc_getProtocol("AMapNaviDriveDataRepresentable") {
            for sel in ["driveManager:updateTrafficLights:", "driveManager:updateTrafficLight:",
                        "driveManager:updateSignalLights:", "driveManager:updateSignalLight:"] {
                let opt = protocol_getMethodDescription(proto, NSSelectorFromString(sel), false, true).name != nil
                let req = protocol_getMethodDescription(proto, NSSelectorFromString(sel), true, true).name != nil
                out.append("\(sel)(\(opt ? "opt存在" : "opt无")/\(req ? "req存在" : "req无"))")
            }
            // 列全协议里含 light/signal 的方法，避免猜错 selector
            var mc: UInt32 = 0
            if let reqs = protocol_copyMethodDescriptionList(proto, true, true, &mc) {
                for i in 0..<Int(mc) {
                    guard let sel = reqs[i].name else { continue }
                    let n = String(cString: sel_getName(sel))
                    if n.lowercased().contains("light") || n.lowercased().contains("signal") { out.append("req:" + n) }
                }
            }
            mc = 0
            if let opts = protocol_copyMethodDescriptionList(proto, false, true, &mc) {
                for i in 0..<Int(mc) {
                    guard let sel = opts[i].name else { continue }
                    let n = String(cString: sel_getName(sel))
                    if n.lowercased().contains("light") || n.lowercased().contains("signal") { out.append("opt:" + n) }
                }
            }
        }
        apiProbe = out.joined(separator: " | ")
        print("[SignalProbe] " + apiProbe)
        if let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? apiProbe.data(using: .utf8)?.write(to: base.appendingPathComponent("signal-probe.txt"))
        }
    }
}


// MARK: - Apple Watch 联动

/// 手机侧只做搬运：导航状态每秒一帧推进手表，箭头与震动都在表上本地跑。
/// 用 applicationContext 而不是 sendMessage —— 手机锁屏/后台时也能送达，
/// 手表错过中间帧也总能拿到最新一帧。
final class WatchNavBridge: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = WatchNavBridge()

    @Published private(set) var watchPaired = false
    @Published private(set) var watchInstalled = false
    @Published private(set) var watchReachable = false
    @Published private(set) var watchLastSeenAt: Date? = nil
    private var cycTxCount = 0
    private var watchRxCount = 0
    private var lastRxHr = 0
    private var lastCycErr = ""

    /// 90 秒内收到过 Watch 任何心跳/心率/指令即视为在线（兼容侧载环境下 isWatchAppInstalled 延迟刷新）
    var isRecentlySeen: Bool {
        guard let t = watchLastSeenAt else { return false }
        return Date().timeIntervalSince(t) < 90
    }

    /// 供主页面「调试信息」展示 WCSession 伴侣状态，一眼定位 installed=false 或通道错误
    var diagSummary: String {
        let s = session
        let act = s?.activationState.rawValue ?? -1
        let p = s?.isPaired ?? watchPaired
        let i = s?.isWatchAppInstalled ?? watchInstalled
        let r = s?.isReachable ?? watchReachable
        let errPart = lastCycErr.isEmpty ? "" : " err=\(lastCycErr)"
        return "act=\(act) paired=\(p ? "✓" : "×") installed=\(i ? "✓" : "×") reachable=\(r ? "✓" : "×") tx=\(cycTxCount) rx=\(watchRxCount) hr=\(lastRxHr)\(errPart)"
    }

    private var session: WCSession?
    private var lastAt = Date.distantPast
    private var lastKey = ""
    private var lastCycAt = Date.distantPast
    /// 上一次发出的完整载荷：胎压单独推送时要在它基础上合并，避免把导航字段冲掉
    /// （updateApplicationContext 是全量覆盖语义）。
    private var lastPayload: [String: Any] = ["state": "idle"]
    private var tpTimer: Timer?
    private var lastTpKey = ""
    // 0.16.2.167：手表退回表盘/未在前台时的本地通知镜像兜底（手机锁屏时由 watchOS 自动震动+亮屏）
    private var notifAuthRequested = false
    private var lastNotifiedSeg = -1
    private var tpLowNotified = false

    func start() {
        guard session == nil, WCSession.isSupported() else {
            if let s = session, s.activationState == .activated { refreshWatchFlags(s) }
            diag("start skipped: session=\(session != nil) supported=\(WCSession.isSupported())")
            return
        }
        let s = WCSession.default
        s.delegate = self
        s.activate()
        session = s
        if s.activationState == .activated { refreshWatchFlags(s) }
        startTpTimer()
        startDiagTimer()
    }

    /// 供「健身」页 / 实时码表屏 onAppear 主动刷新配对与可达状态
    func refreshStatus() {
        if session == nil { start() }
        if let s = session, s.activationState == .activated {
            refreshWatchFlags(s)
        }
    }

    // MARK: 诊断日志（写 Documents/watch_diag.log + NSLog）
    private var diagTimer: Timer?
    private var diagCount = 0

    private func diag(_ s: String) {
        let line = "\(Date()) \(s)"
        NSLog("MotoNavWC \(s)")
        if let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            let url = dir.appendingPathComponent("watch_diag.log")
            if let fh = FileHandle(forWritingAtPath: url.path) {
                fh.seekToEndOfFile()
                fh.write((line + "\n").data(using: .utf8)!)
                fh.closeFile()
            } else {
                try? (line + "\n").data(using: .utf8)?.write(to: url)
            }
        }
    }

    private func snap(_ s: WCSession?) -> String {
        guard let s = s else { return "session=nil" }
        return "state=\(s.activationState.rawValue) paired=\(s.isPaired) installed=\(s.isWatchAppInstalled) reachable=\(s.isReachable)"
    }

    /// 启动后 5 分钟内每 10s 记录一次会话快照，观察配对/安装状态变化。
    private func startDiagTimer() {
        guard diagTimer == nil else { return }
        diagTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.diagCount += 1
            self.diag("heartbeat#\(self.diagCount) \(self.snap(self.session))")
            if self.diagCount >= 30 { self.diagTimer?.invalidate(); self.diagTimer = nil }
        }
    }

    private func requestNotifAuthIfNeeded() {
        guard !notifAuthRequested else { return }
        notifAuthRequested = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func mirrorTurnNotificationIfNeeded(dir: String, dist: Int, road: String, seg: Int, state: String, reachable: Bool) {
        let center = UNUserNotificationCenter.current()
        if state != "nav" {
            lastNotifiedSeg = -1
            center.removeDeliveredNotifications(withIdentifiers: ["motonav.watch.turn"])
            return
        }
        requestNotifAuthIfNeeded()
        if seg != lastNotifiedSeg {
            center.removeDeliveredNotifications(withIdentifiers: ["motonav.watch.turn"])
        }
        // 手表 App 已在前台/HealthKit 常驻可达时，由手表本地精准左右转震动，不重复发通知。
        guard !reachable else { return }
        guard dir != "S", dist >= 0, dist <= 160, seg != lastNotifiedSeg else { return }
        lastNotifiedSeg = seg

        let dirName: String
        switch dir {
        case "L": dirName = "左转"
        case "R": dirName = "右转"
        case "SL": dirName = "左前方"
        case "SR": dirName = "右前方"
        case "U": dirName = "掉头"
        case "A": dirName = "即将到达"
        default: dirName = "直行"
        }
        let content = UNMutableNotificationContent()
        let distText = dist >= 1000 ? String(format: "%.1fkm", Double(dist) / 1000.0) : "\(max(10, (dist / 10) * 10))米"
        content.title = "\(dirName) · \(distText)"
        content.body = road.isEmpty ? "前方路口注意转向" : road
        content.sound = .default
        let req = UNNotificationRequest(identifier: "motonav.watch.turn", content: content, trigger: nil)
        center.add(req, withCompletionHandler: nil)
    }

    private func mirrorTpLowNotificationIfNeeded(reachable: Bool) {
        let t = TpmsManager.shared
        let age = t.lastAdvAt.map { Int(Date().timeIntervalSince($0)) } ?? -1
        let fresh = age >= 0 && age < 300
        let lowKpa = t.lowKpa
        let fLow = fresh && lowKpa > 0 && (t.front?.kpa ?? 0) > 0 && (t.front?.kpa ?? 0) < lowKpa
        let rLow = fresh && lowKpa > 0 && (t.rear?.kpa ?? 0) > 0 && (t.rear?.kpa ?? 0) < lowKpa
        let isLow = fLow || rLow
        let center = UNUserNotificationCenter.current()
        guard isLow else {
            if tpLowNotified {
                tpLowNotified = false
                center.removeDeliveredNotifications(withIdentifiers: ["motonav.watch.tpms"])
            }
            return
        }
        guard !reachable, !tpLowNotified else { return }
        requestNotifAuthIfNeeded()
        tpLowNotified = true
        let fStr = (t.front?.kpa ?? 0) > 0 ? String(format: "%.1f", Double(t.front!.kpa) / 100.0) : "--"
        let rStr = (t.rear?.kpa ?? 0) > 0 ? String(format: "%.1f", Double(t.rear!.kpa) / 100.0) : "--"
        let content = UNMutableNotificationContent()
        content.title = "⚠ 胎压异常"
        content.body = "前/后轮 \(fStr) / \(rStr) bar，请安全停车检查"
        content.sound = .default
        let req = UNNotificationRequest(identifier: "motonav.watch.tpms", content: content, trigger: nil)
        center.add(req, withCompletionHandler: nil)
    }

    /// 胎压不是导航事件，导航中拿帧顺带发；停车待机时靠这个 30s 轮询补发。
    private func startTpTimer() {
        guard tpTimer == nil else { return }
        tpTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.pushTpmsIfNeeded()
        }
    }

    /// 前/后轮读数：kPa、温度、低压阈值、数据年龄（秒，-1 = 从没收到）。
    private func tpFields() -> [String: Any] {
        let t = TpmsManager.shared
        let age = t.lastAdvAt.map { max(0, Int(Date().timeIntervalSince($0))) } ?? -1
        return ["tpF": t.front?.kpa ?? -1,
                "tpR": t.rear?.kpa ?? -1,
                "tpTF": t.front?.tempC ?? -99,
                "tpTR": t.rear?.tempC ?? -99,
                "tpLow": t.lowKpa,
                "tpAge": age]
    }

    /// 待机/导航都跑：读数变了、或从「新鲜」跨到「过期」才真发，避免 30s 无谓唤醒手表。
    private func pushTpmsIfNeeded() {
        guard let s = session, s.activationState == .activated, s.isPaired else {
            diag("tp push blocked \(snap(session))")
            return
        }
        let f = tpFields()
        let fresh = (f["tpAge"] as? Int ?? -1)
        let key = "\(f["tpF"] ?? -1)|\(f["tpR"] ?? -1)|\(fresh < 0 ? "none" : (fresh < 60 ? "ok" : "stale"))"
        guard key != lastTpKey else { return }
        lastTpKey = key
        var payload = lastPayload
        payload.merge(f) { _, new in new }
        lastPayload = payload
        do { try s.updateApplicationContext(payload); diag("tp push ok \(snap(s))") }
        catch { diag("tp push err \(error) \(snap(s))") }
    }

    func push(dir: String, dist: Int, road: String, seg: Int, state: String,
              angle: Int = 0, remainM: Int = 0, eta: Int = 0, speed: Int = 0, lights: Int = 0,
              lcState: Int = -99, lcSec: Int = -1, lcDist: Int = -1,
              force: Bool = false) {
        if session == nil { start() }
        guard let s = session, s.activationState == .activated, s.isPaired else {
            diag("nav push blocked \(snap(session))")
            return
        }
        let now = Date()
        let key = "\(state)|\(dir)|\(seg)|\(lcState)|\(lcSec)"
        // 一秒一帧；换方向、换路口、进出导航、读秒跳变立即发
        guard force || key != lastKey || now.timeIntervalSince(lastAt) >= 1.0 else { return }
        lastAt = now
        lastKey = key
        var payload: [String: Any] = ["state": state, "dir": dir, "dist": dist, "road": road, "seg": seg,
                                      "angle": angle, "remainM": remainM, "eta": eta,
                                      "speed": speed, "lights": lights,
                                      "lc": lcState, "lcSec": lcSec, "lcDist": lcDist]
        payload.merge(tpFields()) { _, new in new }
        lastPayload = payload
        lastTpKey = ""     // 导航帧已经把胎压带上了，下一次轮询重新判断
        do { try s.updateApplicationContext(payload); diag("nav push ok state=\(state) \(snap(s))") }
        catch { diag("nav push err \(error) \(snap(s))") }
        mirrorTurnNotificationIfNeeded(dir: dir, dist: dist, road: road, seg: seg, state: state, reachable: s.isReachable)
        mirrorTpLowNotificationIfNeeded(reachable: s.isReachable)
    }

    /// 0.16.2.243：健身骑行模式实时向 Watch 推送遥测（带单调时间戳，可达时优先 sendMessage 低延迟直达，同时兜底 context）
    func pushCycling(paused: Bool, speed10: Int, avgSpeed10: Int, distM: Int, moveSec: Int,
                     grade10: Int, ascentM: Int, powerW: Int, kcal: Int, lapN: Int,
                     roundPage: Int, roundConnected: Bool, force: Bool = false) {
        if session == nil { start() }
        guard let s = session, s.activationState == .activated, s.isPaired else { return }
        refreshWatchFlags(s)
        let now = Date()
        guard force || now.timeIntervalSince(lastCycAt) >= 0.9 else { return }
        lastCycAt = now
        let payload: [String: Any] = [
            "state": "cyc",
            "ts": now.timeIntervalSince1970,
            "cycPaused": paused ? 1 : 0,
            "cycSpd10": speed10,
            "cycAvg10": avgSpeed10,
            "cycDist": distM,
            "cycSec": moveSec,
            "cycGrade10": grade10,
            "cycAsc": ascentM,
            "cycPow": powerW,
            "cycKcal": kcal,
            "cycLap": lapN,
            "cycRPg": roundPage,
            "cycRConn": roundConnected ? 1 : 0
        ]
        lastPayload = payload
        cycTxCount += 1
        if s.isReachable {
            s.sendMessage(payload, replyHandler: nil) { [weak self] err in
                self?.lastCycErr = err.localizedDescription
                self?.diag("cyc sendMessage err=\(err.localizedDescription)")
                try? s.updateApplicationContext(payload)
            }
        }
        do {
            try s.updateApplicationContext(payload)
            if !lastCycErr.isEmpty { lastCycErr = "" }
        } catch {
            lastCycErr = error.localizedDescription
            diag("cyc context err=\(error.localizedDescription) \(snap(s))")
        }
    }

    /// 0.16.2.243：退出骑行三通道强制送达（sendMessage + updateApplicationContext + transferUserInfo，并附唯一 ts 防去重）
    func stopCycling() {
        if session == nil { start() }
        guard let s = session, s.activationState == .activated, s.isPaired else { return }
        let payload: [String: Any] = [
            "state": "idle",
            "cycPaused": 0,
            "cycStop": 1,
            "ts": Date().timeIntervalSince1970
        ]
        lastPayload = payload
        if s.isReachable {
            s.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        }
        try? s.updateApplicationContext(payload)
        s.transferUserInfo(payload)
        diag("stopCycling sent 3-channel \(snap(s))")
    }

    private func handleIncomingFromWatch(_ msg: [String: Any]) {
        let hrVal = (msg["wHr"] as? Int) ?? (msg["wHr"] as? NSNumber)?.intValue ?? 0
        DispatchQueue.main.async {
            self.watchRxCount += 1
            if hrVal > 0 { self.lastRxHr = hrVal }
            self.watchLastSeenAt = Date()
            self.watchPaired = true
            self.watchInstalled = true
            if let s = self.session, s.activationState == .activated {
                self.watchReachable = s.isReachable
            }
        }
        let active = ((msg["wCyc"] as? Int) ?? (msg["wCyc"] as? NSNumber)?.intValue ?? 0) != 0
        if msg["wPing"] != nil {
            CyclingSession.shared.receiveWatchPing(active: active)
        }
        let hr = (msg["wHr"] as? Int) ?? (msg["wHr"] as? NSNumber)?.intValue
        let kcal = (msg["wKcal"] as? Double) ?? (msg["wKcal"] as? NSNumber)?.doubleValue
        let cad = (msg["wCad"] as? Int) ?? (msg["wCad"] as? NSNumber)?.intValue
        let powW = (msg["wPow"] as? Int) ?? (msg["wPow"] as? NSNumber)?.intValue
        let distM = (msg["wDist"] as? Double) ?? (msg["wDist"] as? NSNumber)?.doubleValue
        let spd10 = (msg["wSpd10"] as? Int) ?? (msg["wSpd10"] as? NSNumber)?.intValue
        if hr != nil || kcal != nil || cad != nil || powW != nil || distM != nil || spd10 != nil {
            CyclingSession.shared.receiveWatchHealth(
                hr: hr ?? 0,
                kcalFromWatch: kcal,
                cadence: cad,
                powerW: powW,
                watchDistM: distM,
                watchSpeedKmh: spd10.map { Double($0) / 10.0 },
                watchActive: active
            )
        }
        if let cmd = msg["wCmd"] as? String {
            CyclingSession.shared.handleWatchCommand(cmd)
        }
    }

    private func refreshWatchFlags(_ s: WCSession) {
        DispatchQueue.main.async {
            self.watchPaired = s.isPaired
            self.watchInstalled = s.isPaired && s.isWatchAppInstalled
            self.watchReachable = s.isReachable
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        diag("activation state=\(activationState.rawValue) err=\(error?.localizedDescription ?? "nil") \(snap(session))")
        refreshWatchFlags(session)
    }
    func sessionReachabilityDidChange(_ session: WCSession) { refreshWatchFlags(session) }
    func sessionWatchStateDidChange(_ session: WCSession) { refreshWatchFlags(session) }
    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        handleIncomingFromWatch(message)
    }
    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        handleIncomingFromWatch(applicationContext)
    }
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        handleIncomingFromWatch(userInfo)
    }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
