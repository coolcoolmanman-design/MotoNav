import SwiftUI
import CoreLocation
import UIKit

/// 0.16.2.212：国内导航「腾讯电摩全套」单引擎会话（TencentNavKit 7.11.1 TNKRideNavManager）：
/// - 路线规划、定位吸附、语音播报、红绿灯读秒（临近最多 2 路口）全部跑在同一个 TNKRideNavManager 内；
/// - 真实导航期间自动挂起 LocationService（第二个 CLLocationManager），确保整机仅 1 个定位引擎独占 GNSS；
/// - 圆屏 100% 复用现有 MapFeeder / BleLink / TextImage 协议（全部 18 套样式、样式 16/17 3D 建筑、磨砂信号灯胶囊均原生生效）。
final class TencentRideSession: NSObject, ObservableObject {
    static let shared = TencentRideSession()

    struct JunctionLight: Identifiable {
        let id: String
        var state: Int
        var countdown: Int
        var distance: Int
        var coord: CLLocationCoordinate2D
        var at: Date
    }

    @Published var routeOptions: [NaviBridge.RouteOption] = []
    @Published var selectedRouteID = -1
    @Published var calculating = false
    @Published var planFailed = false
    @Published var routeReady = false
    @Published var navigating = false
    @Published var emulating = false
    @Published var emuPaused = false
    @Published var emuSpeed = 60
    @Published var showArrived = false

    @Published var info = "选好目的地后由腾讯电摩规划路线"
    @Published var uiDir = "S"
    @Published var uiDist = 0
    @Published var uiRoad = ""
    @Published var uiRemainM = 0
    @Published var uiRemainS = 0
    @Published var uiLights = 0
    @Published var uiSpeed = 0
    @Published var uiTurnImage: UIImage?
    @Published var currentCoord: CLLocationCoordinate2D?
    @Published var currentHeading: Double = 0
    @Published private(set) var junctionLights: [JunctionLight] = []
    @Published private(set) var diagText = "未启动"

    var destCoord: CLLocationCoordinate2D? {
        destLat.isNaN ? nil : CLLocationCoordinate2D(latitude: destLat, longitude: destLng)
    }
    var displayLights: [JunctionLight] {
        let now = Date()
        return junctionLights.filter {
            now.timeIntervalSince($0.at) < 8 && $0.state >= 0 && $0.state <= 2 && $0.distance >= 0 && $0.countdown >= 0
        }
    }

    private var destLat = Double.nan
    private var destLng = Double.nan
    private var manualStart: (lat: Double, lng: Double)?
    private var planSeq = 0
    private var routeKeySent = ""
    private var lastRoadText = ""
    private var lastBottomText = ""
    private var lastTrip = ""
    private var lastSpeedMsg = ""
    private var lastVoice = ""
    private var lastLightDistMsg = ""
    private var startedAt = Date()
    private var tripMeters = 0.0
    private var tripMaxKmh = 0
    private var lastPos: (lat: Double, lng: Double)?
    private var speedAnchorCoord: CLLocationCoordinate2D?
    private var speedAnchorAt = Date.distantPast
    private var lastFallbackGuideAt = Date.distantPast
    private var lastFallbackDistSent = -1
    private var uiDelegateRegistered = false

    private var rawLocCount = 0
    private var rawNavCount = 0
    private var rawLightCount = 0
    private var rawRerouteCount = 0
    private var lastLightDiag = "尚无读秒回调"
    private var lastMatchDiag = "等待定位"

    private static let emuSpeeds = [40, 60, 100, 150]

    // MARK: - 算路

    func setStart(lat: Double, lng: Double) {
        manualStart = (lat, lng)
        if !destLat.isNaN { replan() }
    }

    func clearStart() {
        manualStart = nil
        if !destLat.isNaN { replan() }
    }

    func replan() {
        guard !destLat.isNaN, !destLng.isNaN else { return }
        plan(toLat: destLat, lng: destLng)
    }

    func plan(toLat lat: Double, lng: Double) {
        destLat = lat; destLng = lng
        let key = Settings.shared.tnavKeyInUse
        guard !key.isEmpty else {
            calculating = false; planFailed = true; routeReady = false
            routeOptions = []; selectedRouteID = -1
            info = "请先在「Key 设置」填写腾讯位置服务 Key"
            return
        }
        guard let start = currentStartCoord() else {
            calculating = false; planFailed = true; routeReady = false
            routeOptions = []; selectedRouteID = -1
            info = "正在等待手机定位…"
            return
        }

        // 确保腾讯 SDK 三处隐私合规与 Key 已激活
        TencentLightBridge.shared.activate()
        let mgr = TNKRideNavManager.sharedInstance()
        mgr.vehicleType = TNKRideVehicleType(rawValue: 2)   // eBike 电动自行车/电摩档

        planSeq += 1
        let seq = planSeq
        calculating = true; planFailed = false; routeReady = false
        routeOptions = []; selectedRouteID = -1
        info = "腾讯电摩正在规划路线…"

        let req = TNKRideRouteRequest()
        let origin = TNKSearchNavPoint()
        origin.coordinate = start
        let goal = TNKSearchNavPoint()
        goal.coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lng)
        req.origin = origin
        req.destination = goal

        mgr.searchRoutes(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.planSeq == seq else { return }
                self.calculating = false
                if let error {
                    let ns = error as NSError
                    self.planFailed = true
                    self.info = "腾讯电摩算路失败(\(ns.code))：\(ns.localizedDescription)"
                    return
                }
                guard let routes = result?.routes, !routes.isEmpty else {
                    self.planFailed = true
                    self.info = "腾讯电摩未找到路线（请检查腾讯 Key 是否开通 iOS 导航 SDK）"
                    return
                }
                let opts: [NaviBridge.RouteOption] = routes.enumerated().map { idx, r in
                    let coords = r.routePoints.map { $0.coordinate }
                    let label = r.recommendReason.isEmpty ? "电摩方案 \(idx + 1)" : r.recommendReason
                    return NaviBridge.RouteOption(
                        id: idx,
                        label: label,
                        timeS: max(60, Int(r.totalTime) * 60),
                        length: max(0, Int(r.totalDistance)),
                        lights: max(0, Int(r.trafficLightCount)),
                        toll: 0,
                        coords: coords
                    )
                }
                self.routeOptions = opts
                self.selectedRouteID = opts[0].id
                self.routeReady = true
                self.info = "腾讯电摩：已规划 \(opts.count) 条路线"
                self.prepareMapForSelected()
            }
        }
    }

    func select(routeID: Int) {
        guard routeOptions.contains(where: { $0.id == routeID }) else { return }
        selectedRouteID = routeID
        prepareMapForSelected()
    }

    private func prepareMapForSelected() {
        guard let opt = routeOptions.first(where: { $0.id == selectedRouteID }), opt.coords.count >= 2 else { return }
        let coords = opt.coords.map { (lat: $0.latitude, lng: $0.longitude) }
        MapFeeder.shared.prepareRoute(key: "tnk-\(planSeq)-\(opt.id)", coords: coords)
    }

    private func currentStartCoord() -> CLLocationCoordinate2D? {
        if let m = manualStart { return CLLocationCoordinate2D(latitude: m.lat, longitude: m.lng) }
        if let loc = LocationService.shared.location {
            let g = MapGeo.wgsToGcj(loc.coordinate.latitude, loc.coordinate.longitude)
            return CLLocationCoordinate2D(latitude: g.lat, longitude: g.lng)
        }
        return nil
    }

    // MARK: - 启动 / 控制 / 结束

    func start(emulate: Bool) {
        guard routeReady, !navigating, let opt = routeOptions.first(where: { $0.id == selectedRouteID }) else { return }
        // 停止其他可能冲突的导航/静默会话，确保 TNKRideNavManager 独占定位与圆屏
        NaviBridge.shared.stop()
        NaviBridge.shared.stopCruise()
        WebMotorSession.shared.stop()
        TencentLightBridge.shared.stopRoute()

        let mgr = TNKRideNavManager.sharedInstance()
        mgr.unregisterAllNavDelegates()
        let unUiSel = NSSelectorFromString("unregisterAllUIDelegates")
        if mgr.responds(to: unUiSel) { _ = mgr.perform(unUiSel) }
        mgr.register(self)
        let uiSel = NSSelectorFromString("registerUIDelegate:")
        if mgr.responds(to: uiSel) {
            _ = mgr.perform(uiSel, with: self)
            uiDelegateRegistered = true
        } else {
            uiDelegateRegistered = false
        }
        mgr.vehicleType = TNKRideVehicleType(rawValue: 2)
        mgr.stopNav()

        emulating = emulate
        emuPaused = false
        emuSpeed = 60
        showArrived = false
        navigating = true
        startedAt = Date()
        tripMeters = 0; tripMaxKmh = 0; lastPos = nil
        speedAnchorCoord = nil; speedAnchorAt = .distantPast
        lastFallbackGuideAt = .distantPast; lastFallbackDistSent = -1
        routeKeySent = ""; lastRoadText = ""; lastBottomText = ""; lastTrip = ""
        lastSpeedMsg = ""; lastVoice = ""; lastLightDistMsg = ""
        junctionLights = []
        rawLocCount = 0; rawNavCount = 0; rawLightCount = 0; rawRerouteCount = 0
        lastLightDiag = "等待读秒回调"; lastMatchDiag = "等待定位"
        uiDir = "S"; uiDist = 0; uiRoad = ""; uiRemainM = opt.length; uiRemainS = opt.timeS; uiLights = opt.lights; uiSpeed = 0
        currentCoord = opt.coords.first

        UIApplication.shared.isIdleTimerDisabled = true
        BadgeBridge.shared.forceExitOnNavigation()
        RideRecorder.shared.setRecordingEnabled(!emulate)
        if !emulate {
            LocationService.shared.suspendForAmapNavi(true)
            RideRecorder.shared.start("腾讯电摩导航")
        }

        BleLink.shared.send("C")
        MapFeeder.shared.onNaviStart()
        let routeCoords = opt.coords.map { (lat: $0.latitude, lng: $0.longitude) }
        MapFeeder.shared.prepareRoute(key: "tnk-\(planSeq)-\(opt.id)", coords: routeCoords)

        let sim = mgr.locationSimulator
        if emulate {
            sim.enabled = true
            sim.simulateLocationsType = .alongCurrentRoute
            sim.simulationSpeed = Int32(emuSpeed)
        } else {
            sim.enabled = false
        }

        let ok = mgr.startNav(with: UInt(max(0, selectedRouteID)))
        if !ok {
            stop(reason: "腾讯电摩启动失败（鉴权或路线失效）")
            return
        }
        // 0.16.2.213：开导瞬间即推送路线 + 初始位置 + 初始引导帧，让圆屏立刻切入小地图模式，不再干等 updateNavigationData
        pushRouteIfNeeded()
        let initDist = max(10, opt.length)
        BleLink.shared.send("S,\(initDist)")
        lastFallbackGuideAt = Date()
        lastFallbackDistSent = initDist
        pushTripBanner(remainM: opt.length, remainS: opt.timeS)
        if let first = opt.coords.first {
            let initHdg = opt.coords.count >= 2 ? Self.bearingDeg(from: first, to: opt.coords[1]) : 0
            currentHeading = initHdg
            MapFeeder.shared.onLocation(lat: first.latitude, lng: first.longitude, bearing: initHdg, kmh: 0)
        }
        info = emulate ? "腾讯电摩模拟导航中" : "腾讯电摩导航中"
        refreshDiag()
    }

    func togglePause() {
        guard navigating, emulating else { return }
        emuPaused.toggle()
        let sim = TNKRideNavManager.sharedInstance().locationSimulator
        sim.simulationSpeed = emuPaused ? 0 : Int32(emuSpeed)
    }

    func cycleEmuSpeed() {
        guard navigating, emulating else { return }
        let idx = ((Self.emuSpeeds.firstIndex(of: emuSpeed) ?? 0) + 1) % Self.emuSpeeds.count
        emuSpeed = Self.emuSpeeds[idx]
        if !emuPaused {
            TNKRideNavManager.sharedInstance().locationSimulator.simulationSpeed = Int32(emuSpeed)
        }
    }

    func stop(reason: String = "已退出腾讯电摩导航", sendCancel: Bool = true) {
        let wasEmulating = emulating
        let wasRunning = navigating
        navigating = false
        emulating = false
        emuPaused = false
        UIApplication.shared.isIdleTimerDisabled = false

        let mgr = TNKRideNavManager.sharedInstance()
        mgr.locationSimulator.enabled = false
        mgr.stopNav()
        mgr.unregisterAllNavDelegates()
        let unUiSel = NSSelectorFromString("unregisterAllUIDelegates")
        if mgr.responds(to: unUiSel) { _ = mgr.perform(unUiSel) }
        uiDelegateRegistered = false

        BleLink.shared.dropNavigationTransient()
        BleLink.shared.send("#TL,0")
        BleLink.shared.send("#g")
        if wasRunning {
            Speech.shared.stopNow()
            RideRecorder.shared.finish()
            RideRecorder.shared.setRecordingEnabled(true)
            LocationService.shared.suspendForAmapNavi(false)
            MapFeeder.shared.onNaviEnd()
            if wasEmulating { MapFeeder.shared.clearSimulatedState() }
            if sendCancel { BleLink.shared.send("C") }
        }
        junctionLights = []
        info = reason
        refreshDiag()
    }

    // MARK: - 辅助映射与圆屏推流

    private func pushRouteIfNeeded() {
        guard let opt = routeOptions.first(where: { $0.id == selectedRouteID }), opt.coords.count >= 2 else { return }
        let rk = "tnk-\(planSeq)-\(opt.id)"
        if rk == routeKeySent { return }
        let coords = opt.coords.map { (lat: $0.latitude, lng: $0.longitude) }
        if MapFeeder.shared.onRoute(key: rk, coords: coords, lights: []) {
            routeKeySent = rk
        }
    }

    private func pushToRoundScreenLight(state: Int, countdown: Int, dist: Int, clear: Bool = false) {
        if clear || state < 0 || state > 2 || countdown <= 0 {
            BleLink.shared.send("#TL,0")
            if lastLightDistMsg != "#g" { lastLightDistMsg = "#g"; BleLink.shared.send("#g") }
            return
        }
        let fwStatus: Int = (state == 0) ? 1 : (state == 1 ? 4 : -1)
        let fwDir: Int = (uiDir == "L" || uiDir == "SL") ? 1 : ((uiDir == "R" || uiDir == "SR") ? 2 : 4)
        BleLink.shared.send("#TL,1,\(fwStatus),\(countdown * 1000),\(fwDir),0,1,3000")
        if dist >= 0 && dist <= 300 {
            let rounded = max(10, ((dist + 5) / 10) * 10)
            let g = "#g,\(rounded)"
            if g != lastLightDistMsg { lastLightDistMsg = g; BleLink.shared.send(g) }
        } else if lastLightDistMsg != "#g" {
            lastLightDistMsg = "#g"; BleLink.shared.send("#g")
        }
    }

    private static func mapTurnDir(action: String?, nextTurn: String?) -> String {
        let s = (action?.isEmpty == false ? action! : (nextTurn ?? ""))
        if s.contains("掉头") || s.contains("调头") { return "U" }
        if s.contains("左前") || s.contains("偏左") || s.contains("稍左") { return "SL" }
        if s.contains("右前") || s.contains("偏右") || s.contains("稍右") { return "SR" }
        if s.contains("左") { return "L" }
        if s.contains("右") { return "R" }
        if s.contains("到达") || s.contains("终点") { return "A" }
        return "S"
    }

    private static func coordDistM(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let dLat = (a.latitude - b.latitude) * 111_320.0
        let dLng = (a.longitude - b.longitude) * 111_320.0 * cos(a.latitude * .pi / 180.0)
        return hypot(dLat, dLng)
    }

    private static func bearingDeg(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let dLat = (b.latitude - a.latitude) * 111_320.0
        let dLng = (b.longitude - a.longitude) * 111_320.0 * cos(a.latitude * .pi / 180.0)
        guard hypot(dLat, dLng) > 0.5 else { return 0 }
        var deg = atan2(dLng, dLat) * 180.0 / .pi
        if deg < 0 { deg += 360.0 }
        return deg
    }

    private func pushTripBanner(remainM: Int, remainS: Int) {
        let km = remainM >= 1000 ? String(format: "%.1fkm", Double(remainM) / 1000.0) : "\(remainM)m"
        let eta = Calendar.current.date(byAdding: .second, value: remainS, to: Date()) ?? Date()
        let hh = Calendar.current.component(.hour, from: eta)
        let mm = Calendar.current.component(.minute, from: eta)
        var bottom = String(format: "%@ · %02d:%02d到达", km, hh, mm)
        if uiLights > 0 { bottom += " · \(uiLights)个红绿灯" }
        if bottom != lastBottomText {
            lastBottomText = bottom
            TextImage.send(slot: 1, bottom, maxW: 240, size: 19, minSize: 15)
        }
        let rm = remainM >= 1000 ? (remainM + 50) / 100 * 100 : remainM
        let trip = "#e,\(rm),\(hh * 100 + mm),\(max(0, uiLights))"
        if trip != lastTrip { lastTrip = trip; BleLink.shared.send(trip) }
    }

    private func refreshDiag() {
        let stateTag = navigating ? (emulating ? "模拟中" : "实路导航中") : "待机"
        let uiTag = uiDelegateRegistered ? "UI✓" : "UI×"
        diagText = "腾讯电摩(\(stateTag)·\(uiTag)) | \(lastMatchDiag) | 定位\(rawLocCount) 进度\(rawNavCount) 偏航\(rawRerouteCount) 读秒\(rawLightCount)次 | \(lastLightDiag)"
    }
}

// MARK: - TNKRideNavDelegate

extension TencentRideSession: TNKRideNavDelegate {

    func rideNavManagerDidStart(_ manager: TNKRideNavManager!) {
        DispatchQueue.main.async { [weak self] in
            self?.refreshDiag()
        }
    }

    func rideNavManagerDidStop(_ manager: TNKRideNavManager!) {
        DispatchQueue.main.async { [weak self] in
            self?.refreshDiag()
        }
    }

    func rideNavManager(_ manager: TNKRideNavManager!, didUpdate location: TNKLocation!) {
        guard let location else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.navigating else { return }
            self.rawLocCount += 1
            let matchedValid = CLLocationCoordinate2DIsValid(location.matchedCoordinate)
                && !(location.matchedCoordinate.latitude == 0 && location.matchedCoordinate.longitude == 0)
            let coord = matchedValid ? location.matchedCoordinate : location.location.coordinate
            let heading = location.matchedCourse >= 0 ? location.matchedCourse
                : (location.location.course >= 0 ? location.location.course : self.currentHeading)
            let now = Date()
            var derivedKmh: Int? = nil
            if let anchor = self.speedAnchorCoord {
                let dt = now.timeIntervalSince(self.speedAnchorAt)
                if dt >= 0.6 {
                    let dist = Self.coordDistM(anchor, coord)
                    if dt <= 4.0 && dist >= 1.5 && dist < 120 {
                        derivedKmh = Int((dist / dt * 3.6).rounded())
                    } else if dt >= 2.5 && dist < 1.5 {
                        derivedKmh = 0
                    }
                    self.speedAnchorCoord = coord
                    self.speedAnchorAt = now
                }
            } else {
                self.speedAnchorCoord = coord
                self.speedAnchorAt = now
            }
            let rawSpd: Int
            if location.location.speed >= 0 {
                rawSpd = Int((location.location.speed * 3.6).rounded())
            } else if let dk = derivedKmh {
                rawSpd = dk
            } else {
                rawSpd = self.uiSpeed
            }
            let kmh = self.emulating ? (self.emuPaused ? 0 : self.emuSpeed) : max(0, rawSpd)

            self.currentCoord = coord
            self.currentHeading = heading
            self.uiSpeed = kmh
            if location.remainingDistance >= 0 { self.uiRemainM = Int(location.remainingDistance) }
            if location.remainingTime >= 0 { self.uiRemainS = Int(location.remainingTime) * 60 }
            if location.remainTrafficLightCount >= 0 { self.uiLights = Int(location.remainTrafficLightCount) }

            if let prev = self.lastPos {
                let d = Self.coordDistM(CLLocationCoordinate2D(latitude: prev.lat, longitude: prev.lng), coord)
                if d < 300 { self.tripMeters += d }
            }
            self.lastPos = (coord.latitude, coord.longitude)
            self.tripMaxKmh = max(self.tripMaxKmh, kmh)
            if !self.emulating {
                RideRecorder.shared.fix(location.location)
            }

            MapFeeder.shared.onLocation(lat: coord.latitude, lng: coord.longitude, bearing: heading, kmh: kmh)
            self.pushRouteIfNeeded()
            // 0.16.2.213：若 updateNavigationData 尚未触发，从定位帧保活圆屏导航引导，确保圆屏稳定显示小地图与剩余里程
            if self.rawNavCount == 0 {
                let remDist = max(10, self.uiRemainM)
                if now.timeIntervalSince(self.lastFallbackGuideAt) >= 2.0 || abs(remDist - self.lastFallbackDistSent) >= 20 {
                    self.lastFallbackGuideAt = now
                    self.lastFallbackDistSent = remDist
                    self.uiDist = remDist
                    BleLink.shared.send("\(self.uiDir),\(remDist)")
                    self.pushTripBanner(remainM: self.uiRemainM, remainS: self.uiRemainS)
                }
            }
            let vMsg = "#v,\(kmh)"
            if vMsg != self.lastSpeedMsg { self.lastSpeedMsg = vMsg; BleLink.shared.send(vMsg) }

            self.lastMatchDiag = "spd=\(kmh)km/h hdg=\(Int(heading)) acc=\(Int(location.location.horizontalAccuracy))m \(matchedValid ? "已吸附" : "未吸附")"
            if self.rawLocCount <= 5 || self.rawLocCount % 5 == 0 {
                self.refreshDiag()
            }
        }
    }

    func rideNavManager(_ manager: TNKRideNavManager!, updateNavigationData navigationData: TNKRideNavigationData!) {
        guard let d = navigationData else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.navigating else { return }
            self.rawNavCount += 1
            let dir = Self.mapTurnDir(action: d.action, nextTurn: nil)
            let dist = max(0, Int(d.nextDistanceLeft))
            let remainM = max(0, Int(d.totalDistanceLeft))
            let remainS = max(0, Int(d.totalTimeLeft) * 60)
            let curRoad = d.currentRoadName
            let nextRoad = (d.nextRoadNameOrigin?.isEmpty == false ? d.nextRoadNameOrigin! : d.nextRoadName)

            self.uiDir = dir
            self.uiDist = dist
            self.uiRemainM = remainM
            self.uiRemainS = remainS
            self.uiTurnImage = d.intersectionImage
            if d.currentSpeed >= 0 && !self.emulating {
                self.uiSpeed = Int(d.currentSpeed)
                let vMsg = "#v,\(self.uiSpeed)"
                if vMsg != self.lastSpeedMsg { self.lastSpeedMsg = vMsg; BleLink.shared.send(vMsg) }
            }

            let glassTheme = Settings.shared.theme == 16 || Settings.shared.theme == 17
            let road: String
            if glassTheme {
                if dist > 0 && dist <= 500 && !nextRoad.isEmpty && nextRoad != "无名路" {
                    road = "进入 \(nextRoad)"
                } else if !curRoad.isEmpty && curRoad != "无名路" {
                    road = curRoad
                } else if !nextRoad.isEmpty && nextRoad != "无名路" {
                    road = "进入 \(nextRoad)"
                } else {
                    road = ""
                }
            } else {
                road = !nextRoad.isEmpty && nextRoad != "无名路" ? "进入 \(nextRoad)" : curRoad
            }
            self.uiRoad = road
            self.info = "腾讯电摩：\(dir) \(dist)m · \(road)"

            BleLink.shared.send("\(dir),\(dist)")
            if road != self.lastRoadText {
                self.lastRoadText = road
                if glassTheme { TextImage.send(slot: 0, road, maxW: 300, size: 36, minSize: 26) }
                else { TextImage.send(slot: 0, road, maxW: 290, size: 26, minSize: 18) }
            }

            let km = remainM >= 1000 ? String(format: "%.1fkm", Double(remainM) / 1000.0) : "\(remainM)m"
            let eta = Calendar.current.date(byAdding: .second, value: remainS, to: Date()) ?? Date()
            let hh = Calendar.current.component(.hour, from: eta)
            let mm = Calendar.current.component(.minute, from: eta)
            var bottom = String(format: "%@ · %02d:%02d到达", km, hh, mm)
            if self.uiLights > 0 { bottom += " · \(self.uiLights)个红绿灯" }
            if bottom != self.lastBottomText {
                self.lastBottomText = bottom
                TextImage.send(slot: 1, bottom, maxW: 240, size: 19, minSize: 15)
            }
            let rm = remainM >= 1000 ? (remainM + 50) / 100 * 100 : remainM
            let trip = "#e,\(rm),\(hh * 100 + mm),\(max(0, self.uiLights))"
            if trip != self.lastTrip { self.lastTrip = trip; BleLink.shared.send(trip) }

            if self.rawNavCount <= 5 || self.rawNavCount % 5 == 0 {
                self.refreshDiag()
            }
        }
    }

    func rideNavManager(_ manager: TNKRideNavManager!, updateBriefInfoData briefInfoData: TNKRideNavigationBriefInfoData!) {
        guard let b = briefInfoData else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.navigating else { return }
            let voice = b.voiceText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !voice.isEmpty && voice != self.lastVoice {
                self.lastVoice = voice
                Speech.shared.speak(voice)
            }
            let nav = b.navigation
            let dir = Self.mapTurnDir(action: nil, nextTurn: nav.nextTurn)
            if dir != "S" { self.uiDir = dir }
        }
    }

    func rideNavManager(_ manager: TNKRideNavManager!, didUpdateTrafficLightCountdownInfo info: TNKNonMotorTrafficLightCountdownInfo!) {
        guard let info else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.navigating else { return }
            self.rawLightCount += 1
            let now = Date()
            let c = info.coordinate
            let hasCoord = !(c.latitude == 0 && c.longitude == 0)
            self.junctionLights.removeAll { now.timeIntervalSince($0.at) >= 8 }

            if info.state == .disappear {
                if hasCoord {
                    self.junctionLights.removeAll { Self.coordDistM($0.coord, c) < 28 }
                } else {
                    self.junctionLights.removeAll()
                }
                self.lastLightDiag = "DISAPPEAR(已过路口)"
            } else {
                let rawState = info.state.rawValue
                self.lastLightDiag = "state=\(rawState)(\(TencentLightBridge.stateText(rawState))) sec=\(info.countdown) dist=\(info.distance)m"
                if rawState >= 0 && rawState <= 2 {
                    let item = JunctionLight(
                        id: hasCoord ? String(format: "%.4f,%.4f", c.latitude, c.longitude) : "single",
                        state: rawState,
                        countdown: info.countdown,
                        distance: info.distance,
                        coord: c,
                        at: now
                    )
                    if hasCoord, let idx = self.junctionLights.firstIndex(where: { Self.coordDistM($0.coord, c) < 28 }) {
                        self.junctionLights[idx] = item
                    } else if !hasCoord, let idx = self.junctionLights.firstIndex(where: { $0.id == "single" }) {
                        self.junctionLights[idx] = item
                    } else {
                        self.junctionLights.append(item)
                    }
                    self.junctionLights.sort { $0.distance < $1.distance }
                    if self.junctionLights.count > 2 {
                        self.junctionLights = Array(self.junctionLights.prefix(2))
                    }
                }
            }

            if let first = self.junctionLights.first {
                self.pushToRoundScreenLight(state: first.state, countdown: first.countdown, dist: first.distance)
            } else {
                self.pushToRoundScreenLight(state: -99, countdown: 0, dist: -1, clear: true)
            }
            self.refreshDiag()
        }
    }

    func rideNavManager(_ manager: TNKRideNavManager!, didStartRerouting rerouteReason: TNKRerouteReason) {
        DispatchQueue.main.async { [weak self] in
            self?.rawRerouteCount += 1
            self?.refreshDiag()
        }
    }

    func rideNavManagerWillArriveDestination(_ manager: TNKRideNavManager!) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.navigating else { return }
            let meters = Int(self.tripMeters)
            let minutes = max(1, Int(Date().timeIntervalSince(self.startedAt) / 60))
            let maxKmh = self.tripMaxKmh
            self.stop(reason: "已到达目的地", sendCancel: false)
            self.showArrived = true
            BleLink.shared.send("#O\(meters)/\(minutes)/\(maxKmh)")
            BleLink.shared.send("A,0")
            Speech.shared.speak("已到达目的地")
        }
    }
}

// MARK: - 手机全屏腾讯电摩导航界面

struct TencentRideNaviScreen: View {
    @ObservedObject var session = TencentRideSession.shared
    @ObservedObject var settings = Settings.shared
    let onDismiss: () -> Void
    @State private var mapViewRef: MAMapView?

    var body: some View {
        ZStack {
            TencentRideMapView(
                coords: session.routeOptions.first(where: { $0.id == session.selectedRouteID })?.coords ?? [],
                position: session.currentCoord,
                heading: session.currentHeading,
                night: settings.paletteNight,
                onMapReady: { mapViewRef = $0 }
            )
            .ignoresSafeArea()

            // 地图原位钉住最多 2 个路口红绿灯读秒圆标
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                ZStack {
                    if let mv = mapViewRef {
                        ForEach(session.displayLights) { lc in
                            let pt = mv.convert(lc.coord, toPointTo: mv)
                            if pt.x.isFinite && pt.y.isFinite && pt.x > -40 && pt.y > -40
                                && pt.x < mv.bounds.width + 40 && pt.y < mv.bounds.height + 40 {
                                TrafficLightBadge(state: lc.state, sec: lc.countdown, dist: lc.distance)
                                    .position(pt)
                            }
                        }
                    }
                }
            }
            .allowsHitTesting(false)

            VStack(spacing: 10) {
                topHudCard
                if !session.displayLights.isEmpty {
                    HStack(spacing: 10) {
                        ForEach(Array(session.displayLights.enumerated()), id: \.element.id) { idx, lc in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(lc.state == 0 ? Color.red : (lc.state == 1 ? Color.green : Color.yellow))
                                    .frame(width: 10, height: 10)
                                Text(idx == 0 ? "本路口" : "下路口")
                                    .font(.caption2).foregroundColor(.white.opacity(0.8))
                                Text("\(lc.countdown)s")
                                    .font(.headline.monospacedDigit().bold()).foregroundColor(.white)
                                Text("\(lc.distance)m")
                                    .font(.caption.monospacedDigit()).foregroundColor(.white.opacity(0.8))
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Capsule().fill(Color.black.opacity(0.75)))
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                }
                Spacer()
                // 0.16.2.213：左下角醒目实时车速悬浮卡
                HStack {
                    VStack(spacing: 0) {
                        Text("\(session.uiSpeed)")
                            .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundColor(.white)
                        Text("km/h")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.white.opacity(0.78))
                    }
                    .frame(minWidth: 68)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.78)))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 1))
                    Spacer()
                }
                .padding(.horizontal, 14)
                bottomBar
            }
            .padding(.top, 10)
            .padding(.bottom, 16)
        }
        .onChange(of: session.showArrived) { arrived in
            if arrived {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { onDismiss() }
            }
        }
    }

    private var topHudCard: some View {
        HStack(spacing: 14) {
            if let img = session.uiTurnImage {
                Image(uiImage: img)
                    .resizable().scaledToFit()
                    .frame(width: 44, height: 44)
            } else {
                Image(systemName: turnSymbol(session.uiDir))
                    .font(.system(size: 34, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 44, height: 44)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(session.uiDist >= 1000 ? String(format: "%.1f km", Double(session.uiDist) / 1000) : "\(session.uiDist) 米")
                    .font(.title2.bold().monospacedDigit())
                    .foregroundColor(.white)
                Text(session.uiRoad.isEmpty ? "腾讯电摩导航中" : session.uiRoad)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.white.opacity(0.9))
                    .lineLimit(1)
            }
            Spacer()
            VStack(spacing: 0) {
                Text("\(session.uiSpeed)")
                    .font(.title2.bold().monospacedDigit())
                    .foregroundColor(.white)
                Text("km/h")
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.75))
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.16)))
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color(red: 0.08, green: 0.14, blue: 0.24).opacity(0.92)))
        .padding(.horizontal, 14)
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                let km = session.uiRemainM >= 1000 ? String(format: "%.1f 公里", Double(session.uiRemainM) / 1000) : "\(session.uiRemainM) 米"
                let mins = max(1, session.uiRemainS / 60)
                Text("\(km) · 约 \(mins) 分钟")
                    .font(.headline.monospacedDigit())
                    .foregroundColor(.white)
                Text(session.uiLights > 0 ? "前方 \(session.uiLights) 个红绿灯 · 腾讯电摩" : "腾讯电摩导航")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.75))
            }
            Spacer()
            if session.emulating {
                Button(session.emuPaused ? "继续" : "暂停") { session.togglePause() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Capsule().fill(Color.white.opacity(0.2)))
                Button("\(session.emuSpeed)") { session.cycleEmuSpeed() }
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Capsule().fill(Color.white.opacity(0.2)))
            }
            Button {
                onDismiss()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "gearshape")
                    Text("设置")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Capsule().fill(Color.white.opacity(0.2)))
            }
            Button("结束") {
                session.stop()
                onDismiss()
            }
            .font(.subheadline.weight(.bold))
            .foregroundColor(.white)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Capsule().fill(Color.red))
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.black.opacity(0.84)))
        .padding(.horizontal, 14)
    }

    private func turnSymbol(_ d: String) -> String {
        switch d {
        case "L": return "arrow.turn.up.left"
        case "R": return "arrow.turn.up.right"
        case "SL": return "arrow.up.left"
        case "SR": return "arrow.up.right"
        case "U": return "arrow.uturn.down"
        case "A": return "flag.checkered"
        default: return "arrow.up"
        }
    }
}

private struct TencentRideMapView: UIViewRepresentable {
    let coords: [CLLocationCoordinate2D]
    let position: CLLocationCoordinate2D?
    let heading: Double
    let night: Bool
    let onMapReady: (MAMapView) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MAMapView {
        let m = MAMapView()
        m.delegate = context.coordinator
        m.showsScale = false
        m.showsCompass = false
        m.showsUserLocation = false
        m.isRotateEnabled = true
        m.isRotateCameraEnabled = true
        m.cameraDegree = 40
        m.zoomLevel = 17.5
        DispatchQueue.main.async { onMapReady(m) }
        return m
    }

    func updateUIView(_ m: MAMapView, context: Context) {
        m.mapType = night ? .standardNight : .standard
        if context.coordinator.routeCount != coords.count {
            if let old = context.coordinator.routeLine { m.remove(old) }
            context.coordinator.routeCount = coords.count
            if coords.count >= 2 {
                var pts = coords
                let line = MAPolyline(coordinates: &pts, count: UInt(pts.count))
                context.coordinator.routeLine = line
                m.add(line)
            }
        }
        if let p = position {
            if let old = context.coordinator.puck {
                old.coordinate = p
            } else {
                let a = MAPointAnnotation()
                a.coordinate = p
                context.coordinator.puck = a
                m.addAnnotation(a)
            }
            m.setCenter(p, animated: true)
            m.rotationDegree = CGFloat(heading)
        }
    }

    final class Coordinator: NSObject, MAMapViewDelegate {
        var routeCount = -1
        var routeLine: MAPolyline?
        var puck: MAPointAnnotation?

        func mapView(_ mapView: MAMapView!, rendererFor overlay: MAOverlay!) -> MAOverlayRenderer! {
            guard let line = overlay as? MAPolyline else { return nil }
            let r = MAPolylineRenderer(polyline: line)
            r?.lineWidth = 8
            r?.strokeColor = UIColor(red: 0.12, green: 0.65, blue: 0.98, alpha: 0.95)
            r?.lineJoinType = kMALineJoinRound
            r?.lineCapType = kMALineCapRound
            return r
        }

        func mapView(_ mapView: MAMapView!, viewFor annotation: MAAnnotation!) -> MAAnnotationView! {
            guard annotation === puck else { return nil }
            let id = "tnkPuck"
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: id) ?? MAAnnotationView(annotation: annotation, reuseIdentifier: id)
            let sz: CGFloat = 22
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: sz, height: sz))
            v?.image = renderer.image { ctx in
                UIColor.white.setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: sz, height: sz))
                UIColor(red: 0.0, green: 0.48, blue: 1.0, alpha: 1.0).setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: 3, y: 3, width: sz - 6, height: sz - 6))
            }
            return v
        }
    }
}
