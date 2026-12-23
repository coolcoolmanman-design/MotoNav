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
    /// 0.16.2.206：多路口红绿灯读秒（腾讯 7.11+ 按路口回调，同一时刻最多返回最近 2 个路口）
    struct JunctionLight: Identifiable {
        let id: String
        var state: Int
        var countdown: Int
        var distance: Int
        var coord: CLLocationCoordinate2D
        var at: Date
    }
    @Published private(set) var light = Light()
    /// 临近最多 2 个路口的有序列表（按距离升序），供手机地图原位同时展示近/远两路读秒
    @Published private(set) var junctionLights: [JunctionLight] = []
    /// 红绿灯路口坐标（最近 1 个路口；DISAPPEAR / 会话结束清空）
    @Published private(set) var lightCoord: CLLocationCoordinate2D?
    /// 0.16.2.206：设置页「调试信息」透明诊断（激活/算路/startNav/进度条数/读秒回调及无权限 state）
    @Published private(set) var diagSummary = "未启动"

    /// 给手机导航页地图原位多路口圆标使用（8 秒过期过滤，最多 2 个路口）
    var displayLights: [JunctionLight] {
        let now = Date()
        return junctionLights.compactMap { item in
            let age = now.timeIntervalSince(item.at)
            guard age < 8, item.state >= 0, item.state <= 2, item.distance >= 0, item.countdown >= 0 else { return nil }
            var adjusted = item
            adjusted.countdown = max(0, item.countdown - Int(age))   // 0.16.2.220（L6）按年龄递减
            return adjusted
        }
    }

    /// 给手机导航页读秒胶囊用的展示字段（8 秒过期 + 有数据 + 距离有效才显示）
    var displayField: (state: Int, sec: Int, dist: Int)? {
        guard light.at != .distantPast else { return nil }
        let age = Date().timeIntervalSince(light.at)
        guard age < 8 else { return nil }
        guard light.state >= 0, light.state <= 2 else { return nil }   // 红/绿/黄才上屏
        guard light.distance >= 0, light.countdown >= 0 else { return nil }
        // 0.16.2.220（L6）：countdown 按年龄递减，手表/手机秒数不再滞后数秒
        return (light.state, max(0, light.countdown - Int(age)), light.distance)
    }

    /// 灯态圆点颜色（手机导航页 + 手表共用色板语义）：0红 1绿 2黄
    static func dotColor(_ s: Int) -> Int { s }
    /// 读秒状态变化时通知（主线程）；NaviBridge 用来即时补推一帧手表 payload
    var onLightChange: (() -> Void)?

    private var activated = false
    /// 0.16.2.218：本对象当前是否已注册到 TNKRideNavManager（被 unregisterAllNavDelegates 清掉后置 false）
    private var navDelegateRegistered = false
    private var routeSearching = false
    private var activeSeq = 0              // 会话代际：finish/start 快速交替时丢弃旧回调
    private var lastStartFailLog = Date.distantPast
    private var lastLoggedState = -100     // 读秒日志去重
    private var lastLoggedSec = -100
    private var lastLoggedRemainM = -999999 // 进度日志节流
    private var rawNavDataCount = 0
    private var rawBriefCount = 0
    private var rawLightCount = 0
    private var rawLocCount = 0
    private var rawRerouteCount = 0
    private var rawRerouteOk = 0
    private var rawRerouteFail = 0
    private var diagStage = "未启动"
    private var diagGps = "无回调"
    private var diagLocErr = ""
    private var diagLastLight = "尚无读秒回调"
    /// 0.16.2.209（方向 B）：外部读秒活跃时间戳（5s 内优先于腾讯原生回调，避免互相覆盖）
    private var externalAt = Date.distantPast

    private func refreshDiag() {
        let keyTag = Settings.shared.tnavKeyInUse.isEmpty ? "未填Key" : "已填Key"
        let errTag = diagLocErr.isEmpty ? "" : " | 定位错:\(diagLocErr)"
        let rrTag = rawRerouteCount > 0 ? " 偏航\(rawRerouteCount)(成\(rawRerouteOk)/败\(rawRerouteFail))" : ""
        diagSummary = "\(keyTag) | \(diagStage) | 定位\(rawLocCount) 进度\(rawNavDataCount)/简报\(rawBriefCount)\(rrTag) 读秒\(rawLightCount)次 | GPS:\(diagGps)\(errTag) | \(diagLastLight)"
    }

    private static let stateNames = ["红", "绿", "黄", "无数据权限", "无权限"]
    static func stateText(_ s: Int) -> String {
        (0...4).contains(s) ? stateNames[s] : "?"
    }

    // MARK: - 激活与路线

    /// 激活 SDK（幂等）：补齐腾讯定位 + 地图 + 导航三处隐私合规与 Key，再注册读秒回调
    func activate() {
        if activated { return }
        let key = Settings.shared.tnavKeyInUse
        guard !key.isEmpty else {
            diagStage = "未填腾讯Key"
            refreshDiag()
            NaviDiag.log("tnav: 未填腾讯 key，读秒不可用")
            return
        }
        // 0.16.2.207：动态补齐 TencentLBSLocationManager 与 QMapServices 隐私合规/Key（若存在该选择器则调用）
        if let lbsCls = NSClassFromString("TencentLBSLocationManager") as? NSObject.Type {
            let sel = NSSelectorFromString("setUserAgreePrivacy:")
            if lbsCls.responds(to: sel),
               let meta = object_getClass(lbsCls),
               let imp = class_getMethodImplementation(meta, sel) {
                typealias SetBoolClsIMP = @convention(c) (AnyClass, Selector, Bool) -> Void
                unsafeBitCast(imp, to: SetBoolClsIMP.self)(lbsCls, sel, true)
            }
        }
        if let qmapCls = NSClassFromString("QMapServices") as? NSObject.Type,
           qmapCls.responds(to: NSSelectorFromString("sharedServices")),
           let qmap = qmapCls.perform(NSSelectorFromString("sharedServices"))?.takeUnretainedValue() as? NSObject {
            let privSel = NSSelectorFromString("setPrivacyAgreement:")
            if qmap.responds(to: privSel) {
                typealias SetBoolIMP = @convention(c) (AnyObject, Selector, Bool) -> Void
                if let imp = class_getMethodImplementation(type(of: qmap), privSel) {
                    unsafeBitCast(imp, to: SetBoolIMP.self)(qmap, privSel, true)
                }
            }
            if qmap.responds(to: NSSelectorFromString("setAPIKey:")) {
                qmap.setValue(key, forKey: "APIKey")
            }
        }
        let sv = TNKNavServices.shared()
        sv.setPrivacyAgreement(true)          // 用户已在 App 内同意位置服务；官网隐私政策见 SDK 头文件注释
        sv.key = key
        let mgr = TNKRideNavManager.sharedInstance()
        mgr.register(self)
        navDelegateRegistered = true
        let uiSel = NSSelectorFromString("registerUIDelegate:")
        if mgr.responds(to: uiSel) { _ = mgr.perform(uiSel, with: self) }
        mgr.vehicleType = TNKRideVehicleType(rawValue: 2)   // 2 = 电动自行车档（eBike）              // 电动自行车档位，速度画像最接近摩托
        activated = true
        let bid = Bundle.main.bundleIdentifier ?? "?"
        diagStage = "已激活 v\(sv.sdkVersion()) (\(bid))"
        refreshDiag()
        NaviDiag.log("tnav: activated ver=\(sv.sdkVersion()) bundle=\(bid)")
    }

    /// 高德导航开始：用高德路线坐标串让腾讯还原同一条骑行路线并静默开导
    /// emulate=true 时同步启用腾讯自带的沿路线定位模拟器（与高德模拟导航对齐，方便全链路实测）
    func beginRoute(coords: [CLLocationCoordinate2D], emulate: Bool = false) {
        activate()
        guard activated else { return }
        guard coords.count >= 2 else { NaviDiag.log("tnav: 路线坐标不足"); return }
        // 0.16.2.218：腾讯电摩会话 start/stop 会 unregisterAllNavDelegates，导致本桥接被永久注销、
        // 切回高德后「腾讯读秒：已停止 | GPS:无回调」。登记状态被清掉时，在开始路线前重新注册。
        if !navDelegateRegistered {
            let navMgr = TNKRideNavManager.sharedInstance()
            let navRunning = (navMgr.value(forKey: "running") as? Bool) ?? false
            if !navRunning {
                navMgr.register(self)
                navDelegateRegistered = true
            }
        }

        let seq = { self.activeSeq += 1; return self.activeSeq }()   // 新会话，作废旧回调（不因上次算路未回而丢弃新路线）
        routeSearching = true
        rawNavDataCount = 0; rawBriefCount = 0; rawLightCount = 0
        rawLocCount = 0; rawRerouteCount = 0; rawRerouteOk = 0; rawRerouteFail = 0
        diagGps = "等待"; diagLocErr = ""
        junctionLights = []; light = Light(); lightCoord = nil
        diagStage = "算路中(点串还原)"
        diagLastLight = "等待读秒回调"
        refreshDiag()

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
                    self.diagStage = "纯起终点算路失败(\(ns.code))"
                    self.refreshDiag()
                    self.logFail("tnav: 纯起终点算路也失败 code=\(ns.code) dom=\(ns.domain) \(ns.localizedDescription)")
                    return
                }
                guard let result, !result.routes.isEmpty else {
                    self.diagStage = "算路为空(Key无骑行/iOS权限)"
                    self.refreshDiag()
                    self.logFail("tnav: 纯起终点算路也为空 → 服务端拒绝（大概率 Key 未启用 iOS SDK 或骑行算路无权限）")
                    return
                }
                self.logFail("tnav: 纯起终点算路成功 → 点串还原参数有问题，先用直线路线测读秒")
                self.startNavAndSimulate(mgr: mgr, emulate: emulate, count: result.routes.count, coordRet: result.coordRetCode)
            }
        }
    }

    /// 开导（模拟模式先启用腾讯沿路线模拟器；实路/偏航重算前先 stopNav 防止重复开导返回 false）
    private func startNavAndSimulate(mgr: TNKRideNavManager, emulate: Bool, count: Int, coordRet: Int) {
        mgr.stopNav()
        if emulate {
            let sim = mgr.locationSimulator
            sim.enabled = true
            sim.simulateLocationsType = .alongCurrentRoute
            sim.simulationSpeed = 60
        } else {
            mgr.locationSimulator.enabled = false
        }
        Self.armTrafficLightCountdown(mgr)
        let ok = mgr.startNav(with: 0)
        let bid = Bundle.main.bundleIdentifier ?? "?"
        diagStage = ok
            ? "startNav成功(路线\(count)·ret\(coordRet)\(emulate ? "·模拟" : "·实路"))"
            : "startNav失败(路线\(count)·ret\(coordRet)·\(bid))"
        refreshDiag()
        NaviDiag.log("tnav: startNav=\(ok) 路线数=\(count) coordRet=\(coordRet) emulate=\(emulate) bundle=\(bid)")
        if !ok { logFail("tnav: startNav 失败（routes=\(count) coordRet=\(coordRet) bundle=\(bid)）") }
    }

    /// Key 换了：废弃当前激活态，下次 beginRoute 用新 key 重新激活
    func resetActivation() {
        stopRoute()
        if activated {
            let mgr = TNKRideNavManager.sharedInstance()
            mgr.unregisterAllNavDelegates()
            let unUiSel = NSSelectorFromString("unregisterAllUIDelegates")
            if mgr.responds(to: unUiSel) { _ = mgr.perform(unUiSel) }
        }
        activated = false
        navDelegateRegistered = false
        NaviDiag.log("tnav: key 已更换，等待重新激活")
    }

    /// 0.16.2.218：TencentRideSession 调用 unregisterAllNavDelegates 后清掉登记标记，下次 beginRoute 重新注册
    func noteDelegatesCleared() {
        navDelegateRegistered = false
    }

    /// 0.16.2.219：在 startNav 前置位腾讯 SDK 的红绿灯读秒开关。
    /// TNKRideNavView 的 lightCountDownTimerHidden setter 会调用 [self.navManager setTrafficLightCountdownEnable:!hidden]，
    /// 但 navManager 要等 rideNavManagerDidStart 才绑定，start() 里创建 View 时设置会发给 nil 而丢失；
    /// 必须在 startNav 前直接调用 manager 的 setTrafficLightCountdownEnable:YES，
    /// 让 OnDidStartNavigation 里的 consumePendingTrafficLightCountdownEnable 真正启用读秒。
    static func armTrafficLightCountdown(_ mgr: TNKRideNavManager = TNKRideNavManager.sharedInstance()) {
        let sel = NSSelectorFromString("setTrafficLightCountdownEnable:")
        guard mgr.responds(to: sel),
              let imp = class_getMethodImplementation(type(of: mgr), sel) else {
            NaviDiag.log("tnav: setTrafficLightCountdownEnable: 不存在，跳过读秒开启")
            return
        }
        typealias SetBoolIMP = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(imp, to: SetBoolIMP.self)(mgr, sel, true)
    }

    /// 同步高德模拟导航暂停/继续
    func setSimulatedPaused(_ paused: Bool) {
        guard activated else { return }
        let sim = TNKRideNavManager.sharedInstance().locationSimulator
        guard sim.enabled else { return }
        sim.simulationSpeed = paused ? 0 : Int32(NaviBridge.shared.emuSpeed)
    }

    /// 同步高德模拟导航车速（40/60/100/150 km/h）
    func setSimulatedSpeed(_ kmh: Int) {
        guard activated else { return }
        let sim = TNKRideNavManager.sharedInstance().locationSimulator
        guard sim.enabled else { return }
        sim.simulationSpeed = Int32(kmh)
    }

    /// 0.16.2.209（方向 B）：接入外部红绿灯读秒（UDP 19876 / HTTP JSON，兼容高德车机版 60073 多向读秒）
    /// items 中 state: 0红 1绿 2黄；dir: 1左 2直 3右 0未知
    func applyExternalLights(_ items: [(state: Int, sec: Int, dir: Int)], clear: Bool) {
        let now = Date()
        // 0.16.2.220（审核 L6）：外部读秒先校验 state/sec 合法性，
        // 异常值（sec 负数/天文数字、state 越界）整包丢弃不推屏
        let items = items.filter { (0...2).contains($0.state) && $0.sec >= 0 && $0.sec <= 300 && (0...3).contains($0.dir) }
        if clear || items.isEmpty {
            externalAt = .distantPast
            light = Light()
            junctionLights = []
            lightCoord = nil
            BleLink.shared.send("#TL,0")
            onLightChange?()
            return
        }
        externalAt = now
        let zeroCoord = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        junctionLights = items.prefix(2).enumerated().map { idx, item in
            JunctionLight(id: "ext-\(idx)-\(item.dir)", state: item.state, countdown: item.sec, distance: 0, coord: zeroCoord, at: now)
        }
        if let first = items.first {
            light = Light(state: first.state, countdown: first.sec, distance: 0, at: now)
        }
        lightCoord = nil
        pushMultiToRoundScreen(items)
        onLightChange?()
    }

    /// 推送多向/单向外部读秒到圆屏（#TLS,1,<n>,<dir>,<st>,<ms>,0,1,3000,...；单灯走 #TL,1,...）
    private func pushMultiToRoundScreen(_ items: [(state: Int, sec: Int, dir: Int)]) {
        var rows: [(fwDir: Int, fwStatus: Int, ms: Int)] = []
        var usedDirs = Set<Int>()
        for item in items {
            guard item.state >= 0, item.state <= 2, item.sec > 0 else { continue }
            let fwStatus: Int = (item.state == 0) ? 1 : (item.state == 1 ? 4 : -1)
            let fwDir: Int
            switch item.dir {
            case 1: fwDir = 1       // 左
            case 2: fwDir = 4       // 直
            case 3: fwDir = 2       // 右
            default:
                let d = NaviBridge.shared.uiDir
                fwDir = (d == "L" || d == "SL") ? 1 : ((d == "R" || d == "SR") ? 2 : 4)
            }
            if usedDirs.contains(fwDir) { continue }
            usedDirs.insert(fwDir)
            rows.append((fwDir, fwStatus, min(item.sec, 999) * 1000))
            if rows.count >= 4 { break }
        }
        if rows.isEmpty {
            BleLink.shared.send("#TL,0")
            return
        }
        if rows.count == 1, let r = rows.first {
            BleLink.shared.send("#TL,1,\(r.fwStatus),\(r.ms),\(r.fwDir),0,1,3000")
            return
        }
        let body = rows.map { "\($0.fwDir),\($0.fwStatus),\($0.ms),0,1,3000" }.joined(separator: ",")
        BleLink.shared.send("#TLS,1,\(rows.count),\(body)")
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
        junctionLights = []
        lightCoord = nil
        diagStage = "已停止"
        refreshDiag()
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
        let age = Date().timeIntervalSince(light.at)
        guard age < 8 else { return nil }
        guard light.state >= 0, light.state <= 2, light.countdown >= 0, light.countdown <= 300 else { return nil }
        // 0.16.2.220（L6）：按年龄递减
        return (light.state, max(0, light.countdown - Int(age)), light.distance)
    }
}

// MARK: - TNKRideNavDelegate（全部 @optional，只挑用得着的）

extension TencentLightBridge: TNKRideNavDelegate {

    @objc(rideNavManager:didUpdateTrafficLightCountdownInfo:)
    func rideNavManager(_ manager: TNKRideNavManager, didUpdate info: TNKNonMotorTrafficLightCountdownInfo) {
        // 0.16.2.220（审核 H7）：捕获会话代际，stopRoute 后排队的回调
        // 不许在 #TL,0 清屏后又把读秒推上圆屏
        let seq = activeSeq
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeSeq == seq else { return }
            self.rawLightCount += 1
            let now = Date()
            let c = info.coordinate
            let hasCoord = !(c.latitude == 0 && c.longitude == 0)
            // 先清掉 >8s 未刷新的过期路口
            self.junctionLights.removeAll { now.timeIntervalSince($0.at) >= 8 }

            if info.state == .disappear {
                if hasCoord {
                    self.junctionLights.removeAll { Self.coordDistM($0.coord, c) < 28 }
                } else {
                    self.junctionLights.removeAll()
                }
                self.diagLastLight = "DISAPPEAR(已过路口)"
                NaviDiag.log("tnav: 读秒回调 DISAPPEAR")
            } else {
                let rawState = info.state.rawValue
                self.diagLastLight = "state=\(rawState)(\(Self.stateText(rawState))) sec=\(info.countdown) dist=\(info.distance)m"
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
                if rawState != self.lastLoggedState || info.countdown != self.lastLoggedSec {
                    NaviDiag.log("tnav: 读秒 state=\(rawState)(\(TencentLightBridge.stateText(rawState))) sec=\(info.countdown) dist=\(info.distance)m coord=\(String(format: "%.5f,%.5f", c.latitude, c.longitude))")
                    self.lastLoggedState = rawState
                    self.lastLoggedSec = info.countdown
                }
            }

            if Date().timeIntervalSince(self.externalAt) < 5.0 {
                // 外部读秒正在活跃，不覆盖 UI 与圆屏，仅记录腾讯诊断
                let rawState = info.state.rawValue
                self.diagLastLight = "state=\(rawState)(\(Self.stateText(rawState))) sec=\(info.countdown) dist=\(info.distance)m(外部优先)"
                self.refreshDiag()
                return
            }

            if let first = self.junctionLights.first {
                self.light = Light(state: first.state, countdown: first.countdown, distance: first.distance, at: first.at)
                let fc = first.coord
                self.lightCoord = (fc.latitude == 0 && fc.longitude == 0) ? nil : fc
                self.pushToRoundScreen(state: first.state, countdown: first.countdown)
            } else {
                self.light = Light(state: info.state.rawValue, countdown: -1, distance: -1, at: now)
                self.lightCoord = nil
                self.pushToRoundScreen(state: -99, countdown: 0, clear: true)
            }
            self.refreshDiag()
            self.onLightChange?()
        }
    }

    private static func coordDistM(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let dLat = (a.latitude - b.latitude) * 111_320.0
        let dLng = (a.longitude - b.longitude) * 111_320.0 * cos(a.latitude * .pi / 180.0)
        return hypot(dLat, dLng)
    }

    @objc(rideNavManagerDidStop:)
    func rideNavManagerDidStop(_ manager: TNKRideNavManager) {
        let seq = activeSeq
        DispatchQueue.main.async { [weak self] in
            // H7：旧会话 didStop 排队到新会话后不许清掉新会话的灯
            guard let self, self.activeSeq == seq else { return }
            self.light = Light()
            self.lightCoord = nil
            self.onLightChange?()
        }
    }

    /// 会话真正启动（startNav=true 后异步确认）
    @objc(rideNavManagerDidStart:)
    func rideNavManagerDidStart(_ manager: TNKRideNavManager) {
        let seq = activeSeq
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeSeq == seq else { return }
            self.diagStage = "会话运行中(didStart)"
            self?.refreshDiag()
        }
        NaviDiag.log("tnav: 会话已启动 didStart")
    }

    /// 导航进度（节流：剩余距离每变 500m 记一条，用于确认模拟车在动）
    @objc(rideNavManager:updateNavigationData:)
    func rideNavManager(_ manager: TNKRideNavManager, update navigationData: TNKRideNavigationData) {
        let seq = activeSeq
        let d = navigationData
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeSeq == seq else { return }
            self.rawNavDataCount += 1
            let rem = Int(d.totalDistanceLeft)
            if self.rawNavDataCount <= 3 || self.rawNavDataCount % 5 == 0 {
                self.refreshDiag()
            }
            if self.rawNavDataCount <= 3 || abs(rem - self.lastLoggedRemainM) >= 500 {
                self.lastLoggedRemainM = rem
                NaviDiag.log("tnav: 进度#\(self.rawNavDataCount) 剩余=\(rem)m 路口=\(d.nextDistanceLeft)m 速度=\(d.currentSpeed)")
            }
        }
    }

    /// 投屏信息（备用进度源，前 3 条全记）
    @objc(rideNavManager:updateBriefInfoData:)
    func rideNavManager(_ manager: TNKRideNavManager, update briefInfoData: TNKRideNavigationBriefInfoData) {
        let seq = activeSeq
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeSeq == seq else { return }
            self.rawBriefCount += 1
            if self.rawBriefCount <= 3 || self.rawBriefCount % 5 == 0 {
                self.refreshDiag()
            }
            if self.rawBriefCount <= 3 {
                NaviDiag.log("tnav: brief#\(self.rawBriefCount) 路口=\(briefInfoData.navigation.distanceToTurn)m 路=\(briefInfoData.navigation.roadName)")
            }
        }
    }

    /// GPS 状态变化（确认定位源是否活跃，同步写进调试信息）
    @objc(rideNavManager:gpsStatusDidChange:)
    func rideNavManager(_ manager: TNKRideNavManager, gpsStatusDidChange gpsStatus: TNKGpsStatus) {
        let desc = gpsStatus.description
        let seq = activeSeq
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeSeq == seq else { return }
            self.diagGps = desc
            self.refreshDiag()
        }
        NaviDiag.log("tnav: gps状态=\(desc)")
    }

    /// 导航定位更新回调（确认腾讯定位引擎是否收到位置更新）
    @objc(rideNavManager:didUpdateLocation:)
    func rideNavManager(_ manager: TNKRideNavManager, didUpdate location: TNKLocation) {
        let seq = activeSeq
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeSeq == seq else { return }
            self.rawLocCount += 1
            if self.rawLocCount <= 3 || self.rawLocCount % 10 == 0 {
                self.refreshDiag()
            }
        }
    }

    /// 重新算路（模拟车偏航会触发，能反映定位在动）
    @objc(rideNavManager:didStartRerouting:)
    func rideNavManager(_ manager: TNKRideNavManager, didStartRerouting rerouteReason: TNKRerouteReason) {
        let seq = activeSeq
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeSeq == seq else { return }
            self.rawRerouteCount += 1
            self.refreshDiag()
        }
        NaviDiag.log("tnav: 偏航重算 reason=\(rerouteReason.rawValue)")
    }

    @objc(rideNavManager:rerouteDidSuccess:)
    func rideNavManager(_ manager: TNKRideNavManager, rerouteDidSuccess rerouteresult: TNKRideRerouteResult) {
        let seq = activeSeq
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeSeq == seq else { return }
            self.rawRerouteOk += 1
            self.refreshDiag()
        }
        NaviDiag.log("tnav: 偏航重算成功")
    }

    @objc(rideNavManager:rerouteDidFail:)
    func rideNavManager(_ manager: TNKRideNavManager, rerouteDidFail rerouteresult: TNKRideRerouteResult) {
        let seq = activeSeq
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeSeq == seq else { return }
            self.rawRerouteFail += 1
            self.refreshDiag()
        }
        NaviDiag.log("tnav: 偏航重算失败")
    }

    @objc(rideNavManager:updateLocationFailedWithError:)
    func rideNavManager(_ manager: TNKRideNavManager, updateLocationFailedWithError error: Error) {
        let msg = error.localizedDescription
        let seq = activeSeq
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeSeq == seq else { return }
            self.diagLocErr = msg
            self.refreshDiag()
        }
        NaviDiag.log("tnav: 定位失败 \(msg)")
    }
}

// MARK: - 轻量诊断日志（写进 watch_diag.log 的同一条链路，方便拉回分析）

enum NaviDiag {
    static var append: ((String) -> Void)?
    static func log(_ msg: String) {
        append?(msg)
    }
}
