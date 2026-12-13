// TencentLightBridge.swift
// MotoNav
//
// 红绿灯读秒（TencentNavKit v7.11.x 骑行静默导航）：
//  - 高德仍是唯一主 UI；本类只开一个腾讯「骑行导航」会话，不挂任何 View，不播报
//  - 高德开始导航 → beginRoute(coords:)：把高德路线坐标串做「点串还原」，让腾讯算出同一条骑行路线并开导
//  - 导航中 SDK 约 1Hz 回调 didUpdateTrafficLightCountdownInfo（红/绿 + 剩余秒 + 距离）
//  - 数据由 NaviBridge.pushNav 合进手表 payload（lc/lcSec/lcDist）；导航结束 stopRoute
//  - Key 用腾讯位置服务 key（Settings「key_tnav」，App 内填写），骑行 SDK 对个人非商业免费
//
// 注意：SDK 回调线程非主线程；对外统一抛主线程。读秒数据依赖腾讯与交管合作，城市覆盖不全。

import Foundation
import CoreLocation

final class TencentLightBridge: NSObject, ObservableObject {
    static let shared = TencentLightBridge()

    /// 最新一次红绿灯读秒（主线程可见）
    struct Light {
        var state = -99          // TNKNonMotorTrafficLightState；-99 = 无数据
        var countdown = -1       // 当前灯态剩余秒
        var distance = -1        // 到路口沿路线剩余距离（米）
        var at = Date.distantPast
    }
    @Published private(set) var light = Light()
    /// 红绿灯路口坐标（SDK 回调自带；DISAPPEAR / 会话结束清空）——供地图原位圆标定位
    @Published private(set) var lightCoord: CLLocationCoordinate2D?

    /// 给手机导航页读秒胶囊用的展示字段（8 秒过期 + 有数据 + 距离有效才显示）
    var displayField: (state: Int, sec: Int, dist: Int)? {
        guard light.at != .distantPast else { return nil }
        guard Date().timeIntervalSince(light.at) < 8 else { return nil }
        guard light.state >= 0, light.state <= 2 else { return nil }   // 红/绿/黄才上屏
        guard light.distance >= 0, light.countdown >= 0 else { return nil }
        return (light.state, light.countdown, light.distance)
    }

    /// 灯态圆点颜色（手机导航页 + 手表共用色板语义）：0红 1绿 2黄
    static func dotColor(_ s: Int) -> Int { s }
    /// 读秒状态变化时通知（主线程）；NaviBridge 用来即时补推一帧手表 payload
    var onLightChange: (() -> Void)?

    private var activated = false
    private var routeSearching = false
    private var activeSeq = 0              // 会话代际：finish/start 快速交替时丢弃旧回调
    private var lastStartFailLog = Date.distantPast
    private var lastLoggedState = -100     // 读秒日志去重
    private var lastLoggedSec = -100
    private var lastLoggedRemainM = -999999 // 进度日志节流
    private var rawNavDataCount = 0
    private var rawBriefCount = 0

    private static let stateNames = ["红", "绿", "黄", "无数据权限", "无权限"]
    static func stateText(_ s: Int) -> String {
        (0...4).contains(s) ? stateNames[s] : "?"
    }

    // MARK: - 激活与路线

    /// 激活 SDK（幂等）：隐私协议 + key + 注册读秒回调
    func activate() {
        if activated { return }
        let key = Settings.shared.tnavKeyInUse
        guard !key.isEmpty else {
            NaviDiag.log("tnav: 未填腾讯 key，读秒不可用")
            return
        }
        let sv = TNKNavServices.shared()
        sv.setPrivacyAgreement(true)          // 用户已在 App 内同意位置服务；官网隐私政策见 SDK 头文件注释
        sv.key = key
        let mgr = TNKRideNavManager.sharedInstance()
        mgr.register(self)
        mgr.vehicleType = TNKRideVehicleType(rawValue: 2)   // 2 = 电动自行车档（eBike）              // 电动自行车档位，速度画像最接近摩托
        activated = true
        NaviDiag.log("tnav: activated ver=\(sv.sdkVersion())")
    }

    /// 高德导航开始：用高德路线坐标串让腾讯还原同一条骑行路线并静默开导
    /// emulate=true 时同步启用腾讯自带的沿路线定位模拟器（与高德模拟导航对齐，方便全链路实测）
    func beginRoute(coords: [CLLocationCoordinate2D], emulate: Bool = false) {
        activate()
        guard activated else { return }
        guard coords.count >= 2 else { NaviDiag.log("tnav: 路线坐标不足"); return }

        let seq = { self.activeSeq += 1; return self.activeSeq }()   // 新会话，作废旧回调（不因上次算路未回而丢弃新路线）
        routeSearching = true

        let dest = coords.last!
        let req = TNKRideRouteRequest()
        let origin = TNKSearchNavPoint()
        origin.coordinate = coords[0]
        let goal = TNKSearchNavPoint()
        goal.coordinate = dest
        req.origin = origin
        req.destination = goal

        let opt = TNKRideRouteSearchOption()
        // 点串还原：每隔几点抽一个，控制上传量（点太密服务端也没好处）
        let stride = max(1, coords.count / 160)
        var pts: [TencentLBSLocation] = []
        var idx = 0
        while idx < coords.count {
            let c = coords[idx]
            let cl = CLLocation(coordinate: c,
                                altitude: 0,
                                horizontalAccuracy: 10,
                                verticalAccuracy: -1,
                                course: 0,
                                speed: 0,
                                timestamp: Date())
            let l = TencentLBSLocation()
            l.location = cl
            pts.append(l)
            idx += stride
        }
        if let last = pts.last, last.location.coordinate.latitude != dest.latitude || last.location.coordinate.longitude != dest.longitude {
            let cl = CLLocation(coordinate: dest, altitude: 0, horizontalAccuracy: 10,
                                verticalAccuracy: -1, course: 0, speed: 0, timestamp: Date())
            let l = TencentLBSLocation()
            l.location = cl
            pts.append(l)
        }
        opt.routePointsLocations = pts
        req.searchOption = opt

        NaviDiag.log("tnav: 算路 起点=\(coords[0].latitude),\(coords[0].longitude) 终点=\(dest.latitude),\(dest.longitude) 点数=\(pts.count)")

        let mgr = TNKRideNavManager.sharedInstance()
        mgr.searchRoutes(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.routeSearching = false
                guard seq == self.activeSeq else { NaviDiag.log("tnav: 算路回调已过期，丢弃"); return }
                if let error {
                    let ns = error as NSError
                    self.logFail("tnav: 算路失败 code=\(ns.code) dom=\(ns.domain) \(ns.localizedDescription)，退回纯起终点算路对照")
                    self.beginRoutePlain(from: coords[0], to: dest, emulate: emulate, seq: seq)
                    return
                }
                guard let result, !result.routes.isEmpty else {
                    // 点串还原失败：退回纯起终点算路做对照（区分鉴权问题 vs 点串还原问题）
                    self.logFail("tnav: 点串还原路线为空 coordRet=\(result?.coordRetCode ?? -1)，退回纯起终点算路")
                    self.beginRoutePlain(from: coords[0], to: dest, emulate: emulate, seq: seq)
                    return
                }
                self.startNavAndSimulate(mgr: mgr, emulate: emulate, count: result.routes.count, coordRet: result.coordRetCode)
            }
        }
    }

    /// 纯起终点骑行算路（无点串还原，对照用）
    private func beginRoutePlain(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, emulate: Bool, seq: Int) {
        guard seq == activeSeq else { return }
        let mgr = TNKRideNavManager.sharedInstance()
        let req = TNKRideRouteRequest()
        let origin = TNKSearchNavPoint()
        origin.coordinate = from
        let goal = TNKSearchNavPoint()
        goal.coordinate = to
        req.origin = origin
        req.destination = goal
        mgr.searchRoutes(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self else { return }
                guard seq == self.activeSeq else { return }
                if let error {
                    let ns = error as NSError
                    self.logFail("tnav: 纯起终点算路也失败 code=\(ns.code) dom=\(ns.domain) \(ns.localizedDescription)")
                    return
                }
                guard let result, !result.routes.isEmpty else {
                    self.logFail("tnav: 纯起终点算路也为空 → 服务端拒绝（大概率 Key 未启用 iOS SDK 或骑行算路无权限）")
                    return
                }
                self.logFail("tnav: 纯起终点算路成功 → 点串还原参数有问题，先用直线路线测读秒")
                self.startNavAndSimulate(mgr: mgr, emulate: emulate, count: result.routes.count, coordRet: result.coordRetCode)
            }
        }
    }

    /// 开导（模拟模式先启用腾讯沿路线模拟器）
    private func startNavAndSimulate(mgr: TNKRideNavManager, emulate: Bool, count: Int, coordRet: Int) {
        if emulate {
            let sim = mgr.locationSimulator
            sim.enabled = true
            sim.simulateLocationsType = .alongCurrentRoute
            sim.simulationSpeed = 60
        }
        let ok = mgr.startNav(with: 0)
        NaviDiag.log("tnav: startNav=\(ok) 路线数=\(count) coordRet=\(coordRet) emulate=\(emulate)")
        if !ok { logFail("tnav: startNav 失败（鉴权或路线无效）") }
    }

    /// Key 换了：废弃当前激活态，下次 beginRoute 用新 key 重新激活
    func resetActivation() {
        stopRoute()
        if activated {
            TNKRideNavManager.sharedInstance().unregisterAllNavDelegates()
        }
        activated = false
        NaviDiag.log("tnav: key 已更换，等待重新激活")
    }

    /// 同步高德模拟导航暂停/继续
    func setSimulatedPaused(_ paused: Bool) {
        guard activated else { return }
        let sim = TNKRideNavManager.sharedInstance().locationSimulator
        guard sim.enabled else { return }
        sim.simulationSpeed = paused ? 0 : Double(NaviBridge.shared.emuSpeed)
    }

    /// 同步高德模拟导航车速（40/60/100/150 km/h）
    func setSimulatedSpeed(_ kmh: Int) {
        guard activated else { return }
        let sim = TNKRideNavManager.sharedInstance().locationSimulator
        guard sim.enabled else { return }
        sim.simulationSpeed = Double(kmh)
    }

    /// 同步推送读秒到 ESP32-S3 圆屏（固件 TrafficLightLab 协议：#TL,1,<status>,<ms>,<dir>,0,1,3000）
    private func pushToRoundScreen(state: Int, countdown: Int, clear: Bool = false) {
        if clear || state < 0 || state > 2 || countdown <= 0 {
            BleLink.shared.send("#TL,0")
            return
        }
        let fwStatus: Int = (state == 0) ? 1 : (state == 1 ? 4 : -1)   // 0红→1, 1绿→4, 2黄→-1
        let d = NaviBridge.shared.uiDir
        let fwDir: Int = (d == "L" || d == "SL") ? 1 : ((d == "R" || d == "SR") ? 2 : 4)
        BleLink.shared.send("#TL,1,\(fwStatus),\(countdown * 1000),\(fwDir),0,1,3000")
    }

    /// 高德导航结束
    func stopRoute() {
        activeSeq += 1
        routeSearching = false
        light = Light()
        lightCoord = nil
        pushToRoundScreen(state: -99, countdown: 0, clear: true)
        if activated {
            let mgr = TNKRideNavManager.sharedInstance()
            mgr.locationSimulator.enabled = false
            mgr.stopNav()
            NaviDiag.log("tnav: 停止会话")
        }
    }

    private func logFail(_ msg: String) {
        // 同类失败 30 秒只记一次，避免刷屏
        guard Date().timeIntervalSince(lastStartFailLog) > 30 else { return }
        lastStartFailLog = Date()
        NaviDiag.log(msg)
    }

    /// 给 WatchNavBridge/NaviBridge 取当前读秒字段（无数据返回 nil）
    func currentFields() -> (state: Int, sec: Int, dist: Int)? {
        guard light.at != .distantPast else { return nil }
        // 读秒超过 8 秒没更新（回调断了），视为过期
        guard Date().timeIntervalSince(light.at) < 8 else { return nil }
        guard light.state >= 0 else { return nil }   // 无权限态不上屏
        return (light.state, light.countdown, light.distance)
    }
}

// MARK: - TNKRideNavDelegate（全部 @optional，只挑用得着的）

extension TencentLightBridge: TNKRideNavDelegate {

    func rideNavManager(_ manager: TNKRideNavManager!, didUpdateTrafficLightCountdownInfo info: TNKNonMotorTrafficLightCountdownInfo!) {
        guard let info else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if info.state == .disappear {
                // 路口过了：清掉读秒（distance = -1）
                self.light = Light(state: -99, countdown: -1, distance: -1, at: Date())
                self.lightCoord = nil
                self.pushToRoundScreen(state: -99, countdown: 0, clear: true)
                NaviDiag.log("tnav: 读秒回调 DISAPPEAR")
            } else {
                self.light = Light(state: info.state.rawValue,
                                   countdown: info.countdown,
                                   distance: info.distance,
                                   at: Date())
                self.pushToRoundScreen(state: info.state.rawValue, countdown: info.countdown)
                let c = info.coordinate
                self.lightCoord = (c.latitude == 0 && c.longitude == 0) ? nil : c
                // 状态或秒数变化时记一条（1Hz 回调不刷屏）
                if info.state.rawValue != self.lastLoggedState || info.countdown != self.lastLoggedSec {
                    NaviDiag.log("tnav: 读秒 state=\(info.state.rawValue)(\(TencentLightBridge.stateText(info.state.rawValue))) sec=\(info.countdown) dist=\(info.distance)m coord=\(String(format: "%.5f,%.5f", c.latitude, c.longitude))")
                    self.lastLoggedState = info.state.rawValue
                    self.lastLoggedSec = info.countdown
                }
            }
            self.onLightChange?()
        }
    }

    func rideNavManagerDidStop(_ manager: TNKRideNavManager!) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.light = Light()
            self.lightCoord = nil
            self.onLightChange?()
        }
    }

    /// 会话真正启动（startNav=true 后异步确认）
    func rideNavManagerDidStart(_ manager: TNKRideNavManager!) {
        NaviDiag.log("tnav: 会话已启动 didStart")
    }

    /// 导航进度（节流：剩余距离每变 500m 记一条，用于确认模拟车在动）
    func rideNavManager(_ manager: TNKRideNavManager!, updateNavigationData navigationData: TNKRideNavigationData!) {
        guard let d = navigationData else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.rawNavDataCount += 1
            let rem = Int(d.totalDistanceLeft)
            if self.rawNavDataCount <= 3 || abs(rem - self.lastLoggedRemainM) >= 500 {
                self.lastLoggedRemainM = rem
                NaviDiag.log("tnav: 进度#\(self.rawNavDataCount) 剩余=\(rem)m 路口=\(d.nextDistanceLeft)m 速度=\(d.currentSpeed)")
            }
        }
    }

    /// 投屏信息（备用进度源，前 3 条全记）
    func rideNavManager(_ manager: TNKRideNavManager!, updateBriefInfoData briefInfoData: TNKRideNavigationBriefInfoData!) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.rawBriefCount += 1
            if self.rawBriefCount <= 3 {
                NaviDiag.log("tnav: brief#\(self.rawBriefCount) 路口=\(briefInfoData.navigation.distanceToTurn)m 路=\(briefInfoData.navigation.roadName)")
            }
        }
    }

    /// GPS 状态变化（确认定位源是否活跃）
    func rideNavManager(_ manager: TNKRideNavManager!, gpsStatusDidChange gpsStatus: TNKGpsStatus!) {
        NaviDiag.log("tnav: gps状态=\(gpsStatus?.description ?? "?")")
    }

    /// 重新算路（模拟车偏航会触发，能反映定位在动）
    func rideNavManager(_ manager: TNKRideNavManager!, didStartRerouting rerouteReason: TNKRerouteReason) {
        NaviDiag.log("tnav: 偏航重算 reason=\(rerouteReason.rawValue)")
    }

    func rideNavManager(_ manager: TNKRideNavManager!, updateLocationFailedWithError error: Error!) {
        NaviDiag.log("tnav: 定位失败 \(error.localizedDescription)")
    }
}

// MARK: - 轻量诊断日志（写进 watch_diag.log 的同一条链路，方便拉回分析）

enum NaviDiag {
    static var append: ((String) -> Void)?
    static func log(_ msg: String) {
        append?(msg)
    }
}
