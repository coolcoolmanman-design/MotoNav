import SwiftUI
import WebKit
import MapKit
import CoreLocation
import ObjectiveC
import GoogleMaps   // 0.16.2.188：Google 源手机端真底图（pod GoogleMaps ~> 9.4，iOS 15 兼容的最后大版本）

struct MotorPoint { let lat: Double; let lng: Double; var name = ""; var id = "" }
struct MotorRequest {
    var start: MotorPoint; let end: MotorPoint; var vias: [MotorPoint] = []; var bicycle = false
    var page: URL {
        var c = URLComponents(string: "https://www.amap.com/ssr/dir")!
        c.queryItems = [URLQueryItem(name: "type", value: "4"), .init(name: "fname", value: start.name), .init(name: "flat", value: "\(start.lat)"), .init(name: "flon", value: "\(start.lng)"), .init(name: "dname", value: end.name), .init(name: "dlat", value: "\(end.lat)"), .init(name: "dlon", value: "\(end.lng)"), .init(name: "did", value: end.id)]
        for (key, values) in [("vlat", vias.map { "\($0.lat)" }), ("vlon", vias.map { "\($0.lng)" }), ("vname", vias.map { $0.name })] where !values.isEmpty { c.queryItems?.append(.init(name: key, value: values.joined(separator: "|"))) }
        return c.url!
    }
    static func parse(_ url: URL) throws -> MotorRequest {
        guard url.scheme == "https", url.host == "www.amap.com", url.path == "/ssr/dir", let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw AmapShare.Fail("请使用高德摩托车路线网页") }
        var q: [String: String] = [:]; for item in c.queryItems ?? [] { q[item.name] = item.value }
        guard q["type"] == "4" else { throw AmapShare.Fail("请在网页选择摩托车") }
        func point(_ prefix: String, _ long: String) throws -> MotorPoint {
            let xy = q["\(long)[lnglat]"]?.split(separator: ",")
            let lat = (xy?.count == 2 ? Double(xy![1]) : nil) ?? q["\(prefix)lat"].flatMap(Double.init)
            let lng = (xy?.count == 2 ? Double(xy![0]) : nil) ?? q["\(prefix)lon"].flatMap(Double.init)
            guard let la = lat, let lo = lng, valid(la, lo) else { throw AmapShare.Fail("网页缺少有效起终点坐标") }
            return MotorPoint(lat: la, lng: lo, name: q["\(long)[name]"] ?? q["\(prefix)name"] ?? "", id: q["\(long)[id]"] ?? q["\(prefix)id"] ?? "")
        }
        var vias: [MotorPoint] = []; var bicycle = false
        let lat = (q["vlat"] ?? "").split(separator: "|"), lng = (q["vlon"] ?? "").split(separator: "|")
        guard lat.count == lng.count, lat.count <= 16 else { throw AmapShare.Fail("途经点格式错误") }
        if !lat.isEmpty {
            for i in lat.indices { guard let la = Double(lat[i]), let lo = Double(lng[i]), valid(la,lo) else { throw AmapShare.Fail("途经点坐标错误") }; vias.append(MotorPoint(lat: la,lng: lo)) }
        } else {
            for i in 0..<16 {
                guard let text = q["via[\(i)][lnglat]"] else { break }; let xy = text.split(separator: ",")
                guard xy.count == 2, let lo = Double(xy[0]), let la = Double(xy[1]), valid(la,lo) else { throw AmapShare.Fail("途经点坐标错误") }
                vias.append(MotorPoint(lat: la, lng: lo, name: q["via[\(i)][name]"] ?? ""))
            }
            guard q["via[16][lnglat]"] == nil, q["vid"] == nil || !vias.isEmpty else { throw AmapShare.Fail("途经点缺少坐标或数量过多") }
        }
        return try MotorRequest(start: point("f", "from"), end: point("d", "to"), vias: vias)
    }
    static func valid(_ lat: Double, _ lng: Double) -> Bool { lat.isFinite && lng.isFinite && abs(lat) <= 90 && abs(lng) <= 180 }
}
struct MotorStep { let instruction: String; let road: String; let action: String; let end: Int
    var start = 0; var distance = 0; var duration = 0
    var dir: String { action.contains("掉头") ? "U" : action.contains("左前") || action.contains("靠左") ? "SL" : action.contains("右前") || action.contains("靠右") ? "SR" : action.contains("左") ? "L" : action.contains("右") ? "R" : "S" }
}
struct MotorTrafficSeg {
    let startM: Int
    let endM: Int
    let status: Int      // 2=缓行(黄), 3=拥堵(红), 4=严重拥堵(深红)
}
struct MotorRoute: Identifiable {
    let id = UUID(); let request: MotorRequest; let points: [MotorPoint]; let steps: [MotorStep]; let seconds: Int
    let routeName: String; let advisories: [String]; let hasTolls: Bool; let trafficSegments: [MotorTrafficSeg]
    private let cumulative: [Double]
    private let coordinates: [(lat:Double,lng:Double)]
    init(request: MotorRequest, points: [MotorPoint], steps: [MotorStep], seconds: Int,
         routeName: String = "", advisories: [String] = [], hasTolls: Bool = false,
         trafficSegments: [MotorTrafficSeg] = []) {
        self.request=request;self.points=points;self.steps=steps;self.seconds=seconds
        self.routeName=routeName;self.advisories=advisories;self.hasTolls=hasTolls;self.trafficSegments=trafficSegments
        cumulative=RouteShape(points:points).cum
        coordinates=points.map{($0.lat,$0.lng)}
    }
    var cum: [Double] { cumulative }
    var totalMeters:Int {let supplied=steps.reduce(0){$0+max(0,$1.distance)};return supplied>0 ? supplied : Int(cumulative.last ?? 0)}
    var segmentRoads: [String] {
        guard points.count>1 else { return [] }
        var roads=[String](repeating:"",count:points.count-1)
        for step in steps where step.start<step.end {
            let lower=max(0,min(roads.count,step.start)),upper=max(lower,min(roads.count,step.end))
            for i in lower..<upper { roads[i]=step.road }
        }
        return roads
    }
    var coords: [(lat: Double,lng: Double)] { coordinates }
}
enum MotorArrival {
    static func confirmed(remaining: Int, offset: Double, endpointDistance: Double) -> Bool {
        remaining <= 15 && offset <= 35 && endpointDistance <= 35
    }
}
enum MotorRoutes {
    static let ua = "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"
    private final class NoRedirects: NSObject,URLSessionTaskDelegate {
        func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void) {completionHandler(nil)}
    }
    static func fromShare(_ r: AmapShare.Route) -> MotorRoute {
        let points = r.pts.map { MotorPoint(lat: $0.lat,lng: $0.lng) }
        let request = MotorRequest(start: MotorPoint(lat:r.startLat,lng:r.startLng,name:r.startName),end:MotorPoint(lat:r.endLat,lng:r.endLng,name:r.endName),bicycle:r.kind == "自行车")
        var cursor = 0
        let steps: [MotorStep] = r.roads.map { road in
            if let end = road.pts.last {
                cursor = (cursor..<points.count).min { NaviBridge.distM(points[$0].lat,points[$0].lng,end.lat,end.lng) < NaviBridge.distM(points[$1].lat,points[$1].lng,end.lat,end.lng) } ?? cursor
            }
            return MotorStep(instruction:road.name,road:road.name,action:road.name,end:cursor)
        }
        return MotorRoute(request:request,points:points,steps:steps.isEmpty ? [MotorStep(instruction:"沿路线前进",road:"",action:"",end:points.count-1)] : steps,seconds:r.timeS)
    }
    static func load(_ request: MotorRequest) async throws -> [MotorRoute] {
        // 国外导航：按成对选择的 Apple/Google 源规划，国内高德/天地图链路完全不碰。
        if Settings.shared.overseasNav {
            return try await OverseasRouteQuery.load(request, provider: Settings.shared.overseasProvider)
        }
        if request.bicycle { return try await BicycleRouteQuery.load(request) }
        var url = URLComponents(string: "https://amap-pc-ssr.amap.com/ssr/api/getMotorRoutePlan")!
        url.queryItems = [.init(name: "fromX", value: "\(request.start.lng)"), .init(name: "fromY", value: "\(request.start.lat)"), .init(name: "toX", value: "\(request.end.lng)"), .init(name: "toY", value: "\(request.end.lat)")]
        if !request.start.id.isEmpty { url.queryItems?.append(.init(name: "originid",value: request.start.id)) }
        if !request.end.id.isEmpty { url.queryItems?.append(.init(name: "destinationid",value: request.end.id)) }
        if !request.vias.isEmpty { url.queryItems?.append(.init(name: "waypoints",value: request.vias.map { "\($0.lng),\($0.lat)" }.joined(separator: ";"))) }
        var req = URLRequest(url: url.url!); req.timeoutInterval = MotorReroutePolicy.requestTimeout
        req.setValue(ua, forHTTPHeaderField: "User-Agent"); req.setValue("https://www.amap.com/",forHTTPHeaderField: "Referer")
        // The persistent WK cookie store owns login state. Never print or export cookies.
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            DispatchQueue.main.async {WKWebsiteDataStore.default().httpCookieStore.getAllCookies {continuation.resume(returning:$0)}}
        }
        let targetHost = url.host ?? ""
        let domainCookies = cookies.filter { c in
            let domain = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
            return (targetHost == domain || targetHost.hasSuffix("." + domain)) && (url.path.hasPrefix(c.path)) && (c.expiresDate == nil || c.expiresDate! > Date())
        }
        for (key,value) in HTTPCookie.requestHeaderFields(with: domainCookies) { req.setValue(value, forHTTPHeaderField: key) }
        let config=URLSessionConfiguration.ephemeral
        config.httpCookieStorage=nil;config.httpShouldSetCookies=false
        let session=URLSession(configuration:config,delegate:NoRedirects(),delegateQueue:nil)
        defer{session.finishTasksAndInvalidate()}
        let (bytes, response) = try await session.data(for: req)
        if let response=response as? HTTPURLResponse {
            var fields:[String:String]=[:]
            for (key,value) in response.allHeaderFields {fields[String(describing:key)]=String(describing:value)}
            for cookie in HTTPCookie.cookies(withResponseHeaderFields:fields,for:req.url!) {
                let domain=cookie.domain.trimmingCharacters(in:CharacterSet(charactersIn:"."))
                guard targetHost==domain || targetHost.hasSuffix("."+domain) else{continue}
                await withCheckedContinuation { (c:CheckedContinuation<Void,Never>) in
                    DispatchQueue.main.async {WKWebsiteDataStore.default().httpCookieStore.setCookie(cookie){c.resume()}}
                }
            }
            if [401,403].contains(response.statusCode) {throw AmapShare.Fail("高德要求登录或网页验证，请点“高德登录／验证”处理后重试")}
            if response.statusCode==429 {throw AmapShare.Fail("请求较频繁，请稍后再试")}
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200, bytes.count <= 8*1024*1024 else { throw AmapShare.Fail("网页算路请求失败或数据过大") }
        return try parse(bytes, request: request)
    }
    static func parse(_ bytes: Data, request: MotorRequest) throws -> [MotorRoute] {
        guard let json = try JSONSerialization.jsonObject(with: bytes) as? [String: Any], (json["code"] as? NSNumber)?.intValue == 1,
              let paths = json["data"] as? [[String: Any]], (1...10).contains(paths.count) else { throw AmapShare.Fail("高德未返回摩托车路线，请回网页检查登录或验证提示") }
        return try paths.map { path in
            guard let steps = path["steps"] as? [[String: Any]], !steps.isEmpty, steps.count <= 10000 else { throw AmapShare.Fail("路线缺少分段") }
            var points: [MotorPoint] = [], instructions: [MotorStep] = []
            for step in steps {
                let start=max(0,points.count-1)
                guard let poly = step["polyline"] as? String, !poly.isEmpty else { throw AmapShare.Fail("路线缺少坐标") }
                for pair in poly.split(separator: ";") {
                    let xy = pair.split(separator: ","); guard xy.count == 2, let lo = Double(xy[0]), let la = Double(xy[1]), MotorRequest.valid(la,lo) else { throw AmapShare.Fail("无效路线坐标") }
                    if let p = points.last { if p.lat == la && p.lng == lo { continue }; guard NaviBridge.distM(p.lat,p.lng,la,lo) < 5000 else { throw AmapShare.Fail("路线不连续") } }
                    guard points.count < 150000 else { throw AmapShare.Fail("路线过长") }; points.append(MotorPoint(lat: la,lng: lo))
                }
                instructions.append(MotorStep(instruction: step["instruction"] as? String ?? "", road: step["road_name"] as? String ?? "", action: (step["navi"] as? [String: Any])?["action"] as? String ?? "", end: max(0,points.count-1),start:start,distance:(step["step_distance"] as? NSNumber)?.intValue ?? 0,duration:((step["cost"] as? [String:Any])?["duration"] as? NSNumber)?.intValue ?? 0))
            }
            guard points.count >= 2 else { throw AmapShare.Fail("路线坐标不足") }
            let total=RouteShape(points:points).cum.last ?? 0
            guard total>=3,total<=5_000_000 else{throw AmapShare.Fail("路线长度无效")}
            return MotorRoute(request: request, points: points, steps: instructions, seconds: ((path["cost"] as? [String: Any])?["duration"] as? NSNumber)?.intValue ?? 0)
        }
    }
}

/// Independent route following. Never converts motor or bicycle routes into a drive SDK route.
final class WebMotorSession: ObservableObject {
    static let shared = WebMotorSession()
    @Published var route: MotorRoute?
    @Published var running = false
    @Published var simulation = false
    @Published var paused = false
    @Published var speed = 60
    @Published var remaining = 0
    @Published var instruction = ""
    @Published var status = ""
    @Published var position: MotorPoint?
    @Published var arrived = false
    @Published var overview = false
    @Published var fitnessCyclingActive = false
    @Published var dismissRequested = false
    static var viewPresented = false
    private var cum: [Double] = [], progress = 0.0, timer: Timer?, token = UUID(), announced = ""
    private var stepIndex = 0, rerouting = false
    private var reroutePolicy = MotorReroutePolicy(), rerouteTask: Task<Void, Never>?
    private var routeTolerance = 25.0
    private var roadSent = "", footerSent = ""
    private var lastBleSpeed = "", lastBleTurn = "", lastBleTrip = "", lastBleWeak = "", lastBleTraffic = ""
    private var weakSentAt = 0.0   // 0.16.2.220（M10）：#x,1 去重，弱信号时不再每秒发
    private var lastMapFeedAt: TimeInterval = 0
    private var startedAt = Date(), tripMeters = 0.0, tripMax = 0, previousFix: CLLocation?
    private var viaProgress: [Double] = [], nextVia = 0, lastFix: Date?
    private var tracker: MotorRouteTracker?
    private var confirmedArrival=false
    private var metadataSuspended=false
    private var simulationTick: TimeInterval?
    private var realHeading: Double?
    private var replanStartedAt = 0.0
    @Published var turnMetres = 0
    @Published var turnDirection = "S"
    @Published var remainingSeconds = 0
    /// 0.16.2.253：NavKit 上拉抽屉逐段实时转向与已行统计
    @Published var currentStepIndex = 0
    var traveledMeters: Int { Int(progress.rounded()) }
    var elapsedSeconds: Int { max(0, Int(Date().timeIntervalSince(startedAt))) }
    /// 0.16.2.186：下一个转向预告（Apple Maps 风格「之后」条）
    @Published var nextInstruction = ""
    @Published var currentRoad = ""
    @Published var nextTurnMetres = 0
    /// 地图车头向上用的航向（度，正北为 0，顺时针）
    @Published private(set) var headingDegrees: Double = 0
    private var watchdog: Timer?
    func start(_ route: MotorRoute, simulate: Bool, fitnessCycling: Bool = false) {
        guard route.points.count>=2,!route.steps.isEmpty,!NaviBridge.shared.navigating,
              (route.cum.last ?? 0)>=3,(route.cum.last ?? 0)<=5_000_000,
              route.steps.allSatisfy({route.points.indices.contains($0.end)}) else { return }
        stop(); NaviBridge.shared.stop(); NaviBridge.shared.stopCruise()
        self.route = route; cum = route.cum; progress = 0; stepIndex = 0; simulation = simulate; paused = false; arrived = false; running = true
        fitnessCyclingActive = fitnessCycling; dismissRequested = false
        tracker=MotorRouteTracker(route.points);confirmedArrival=false;metadataSuspended=false;simulationTick=nil;realHeading=nil
        speed = fitnessCycling ? 25 : 60; reroutePolicy.reset(); routeTolerance = 25; nextVia = 0; lastFix = nil; viaProgress = route.request.vias.map { v in nearestAlong(v) }
        roadSent = ""; footerSent = ""
        lastBleSpeed = ""; lastBleTurn = ""; lastBleTrip = ""; lastBleWeak = ""; lastBleTraffic = ""
        lastMapFeedAt = 0
        startedAt = Date(); tripMeters = 0; tripMax = 0; previousFix = nil
        announced = ""; status = simulate ? (fitnessCycling ? "模拟路线骑行" : "模拟导航") : (fitnessCycling ? "路线骑行中" : "定位导航"); token = UUID()
        UIApplication.shared.isIdleTimerDisabled = true
        BadgeBridge.shared.forceExitOnNavigation()
        MapFeeder.shared.onNaviStart(); BleLink.shared.send("C")
        MapFeeder.shared.prepareRoute(key: route.id.uuidString, coords: route.coords)
        // 0.16.2.243：「选路线骑行」在 "C" 清屏之后立即启动 CyclingSession(.route)，
        // 确保圆屏稳定进入三页健身骑行模式且不与导航页互相覆盖。
        if fitnessCycling {
            CyclingSession.shared.start(mode: .route, simulated: simulate, presentLiveScreen: false)
        }
        if Settings.shared.overseasNav {
            OverseasOsmMetadata.shared.load(route)
        } else {
            WebRouteMetadata.shared.load(route)
        }
        let sessionToken=token
        // 0.16.2.220（L4）：.common mode，滚动/拖动地图时 watchdog 不暂停
        watchdog=Timer(timeInterval:1,repeats:true) { [weak self] _ in
            guard let self=self,self.running,self.token==sessionToken,!self.simulation else { return }
            if let id=self.reroutePolicy.expired(now:ProcessInfo.processInfo.systemUptime) {
                self.rerouteTask?.cancel()
                self.finishReroute(id, success:false)
                self.status="重算超时，保留原路线"
            }
            if self.lastFix == nil || Date().timeIntervalSince(self.lastFix!)>3 {
                if Settings.shared.overseasNav {
                    OverseasOsmMetadata.shared.push(route:route,progress:self.progress,fresh:false,speed:0)
                } else {
                    WebRouteMetadata.shared.push(route:route,progress:self.progress,fresh:false,speed:0)
                }
                if Date().timeIntervalSince(self.lastFix ?? self.startedAt)>10 {
                    self.status="GPS 信号弱，等待新定位"
                    // 0.16.2.220（M10）：#x,1 只在状态变化/每 10s 补发一次，
                    // 不再每秒与地图 bulk 抢带宽
                    let nowU = ProcessInfo.processInfo.systemUptime
                    if self.lastBleWeak != "#x,1" || nowU - self.weakSentAt >= 10 {
                        self.lastBleWeak = "#x,1"; self.weakSentAt = nowU
                        BleLink.shared.send("#x,1")
                    }
                    // 0.16.2.220（M3 同类）：弱定位持续时车速归零，不冻结在最后值
                    if self.speed != 0 {
                        self.speed = 0
                        if self.lastBleSpeed != "#v,0" { self.lastBleSpeed = "#v,0"; BleLink.shared.send("#v,0") }
                    }
                }
            }
        }
        if let watchdog { RunLoop.main.add(watchdog, forMode: .common) }
        // 轨迹 Tab：模拟导航与健身路线骑行均不写入普通导航记录（健身骑行由 CyclingSession 完整记录含心率/海拔并手动确认）
        RideRecorder.shared.setRecordingEnabled(!simulate && !fitnessCycling)
        if simulate {
            // 0.16.2.224：模拟导航也开后台定位保活，切后台 Timer/onLocation 继续跑、
            // M04 缓存回放不断（旧版模拟切后台进程挂起、建筑约 25s 后消失）；stop 已有 setPrecise(false) 对应。
            LocationService.shared.setPrecise(true)
            let generation = token
            timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                guard let self = self, self.running, self.token == generation else { return }
                let now=ProcessInfo.processInfo.systemUptime
                let dt=min(2,max(0,self.simulationTick.map{now-$0} ?? 0.25));self.simulationTick=now
                if self.paused{
                    if self.fitnessCyclingActive {
                        let p = self.at(self.progress)
                        CyclingSession.shared.ingestRouteTelemetry(speedKmh: 0, progressM: self.progress, paused: true, simulated: true, lat: p.lat, lng: p.lng, heading: self.headingDegrees)
                    }
                    return
                }
                self.progress = min(self.cum.last ?? 0, self.progress + Double(self.speed)/3.6*dt)
                let p=self.at(self.progress)
                if let match=self.tracker?.update(p,accuracy:3,now:ProcessInfo.processInfo.systemUptime) {self.confirmedArrival=match.arrived}
                self.render(p, off: 0)
            }
            if let timer { RunLoop.main.add(timer, forMode: .common) }
        } else {
            if !fitnessCycling { RideRecorder.shared.start("网页路线导航") }
            LocationService.shared.setPrecise(true)
        }
        render(route.points[0], off: 0)
        Weather.shared.requestSilent()   // 0.16.2.226：按模拟/导航起点城市查天气（跨城缓存失效）
    }
    func stop(sendCancel:Bool=true, triggerCyclingFinish:Bool=true) {
        // 0.16.2.220（审核 M10）：没在跑就直接返回。旧版无条件清屏蔽/熄屏：
        // start 内部先 stop、高德导航中误调 stop 会清掉其他会话状态、
        // 让正在导航的手机熄屏（isIdleTimerDisabled=false）。
        guard running else { return }
        let wasFitness = fitnessCyclingActive
        let wasSim = simulation
        fitnessCyclingActive = false
        // ui.5：会话结束丢弃导航瞬时帧，避免重连/队列尾帧把圆屏拉回「剩余 0」导航页。
        // 到达分支在 stop() 之后才发 #O 与 A,0，顺序正确。
        BleLink.shared.dropNavigationTransient()
        token = UUID(); timer?.invalidate(); timer = nil
        watchdog?.invalidate();watchdog=nil;WebRouteMetadata.shared.stop();OverseasOsmMetadata.shared.stop()
        rerouteTask?.cancel(); rerouteTask=nil; reroutePolicy.reset()
        if rerouting { BleLink.shared.send("#y,0") }
        if running { Speech.shared.stopNow(); RideRecorder.shared.finish(); RideRecorder.shared.setRecordingEnabled(true); MapFeeder.shared.onNaviEnd(); if sendCancel {BleLink.shared.send("C")}; LocationService.shared.setPrecise(false) }
        running = false; rerouting = false; UIApplication.shared.isIdleTimerDisabled = false
        if wasFitness && CyclingSession.shared.isActive {
            if wasSim {
                CyclingSession.shared.discardRide()
            } else if triggerCyclingFinish {
                CyclingSession.shared.freezeForFinish()
                if Self.viewPresented {
                    dismissRequested = true
                } else {
                    CyclingSession.shared.presentFinishScreen()
                }
            }
        }
    }
    private func at(_ distance: Double) -> MotorPoint {
        guard let route = route else { return MotorPoint(lat: 0,lng: 0) }
        var lo = 1, hi = cum.count-1
        while lo < hi { let mid = (lo+hi)/2; if cum[mid] < distance { lo = mid+1 } else { hi = mid } }
        let ratio = min(1,max(0,(distance-cum[lo-1])/max(0.001,cum[lo]-cum[lo-1])))
        let a = route.points[lo-1], b = route.points[lo]
        return MotorPoint(lat: a.lat+(b.lat-a.lat)*ratio,lng: a.lng+(b.lng-a.lng)*ratio)
    }
    func onFix(_ l: CLLocation) {
        guard running, !simulation else { return }
        // 0.16.2.220（审核 H5）：精度超门槛/过期帧不再整帧静默吞掉——
        // 至少让 watchdog 知道「有帧但弱」，状态文案说清，不误报无 GPS。
        guard l.horizontalAccuracy >= 0, l.horizontalAccuracy <= 60, abs(l.timestamp.timeIntervalSinceNow) < 15,
              lastFix == nil || l.timestamp > lastFix! else {
            if !rerouting { status = "GPS 信号弱（精度 \(Int(max(0, l.horizontalAccuracy))) 米），等待更好定位" }
            return
        }
        let g = MapGeo.wgsToGcj(l.coordinate.latitude,l.coordinate.longitude),point=MotorPoint(lat:g.lat,lng:g.lng)
        guard let match=tracker?.update(point,accuracy:l.horizontalAccuracy,now:ProcessInfo.processInfo.systemUptime) else{return}
        lastFix = l.timestamp;confirmedArrival=match.arrived
        if let previous = previousFix { let d = l.distance(from: previous); if d < 300 { tripMeters += d } }
        // 0.16.2.220（审核 H5）：多普勒无效（l.speed=-1，真机常见）时用
        // LocationService 位移推速兜底，海外车速不再恒 0（.219 在高德链路
        // 修掉的问题，海外链路原样存在）。推速也无样本时才归零。
        let measuredSpeed: Double
        if LocationService.hasValidDopplerSpeed(l) {
            measuredSpeed = min(250, max(0, l.speed * 3.6))
        } else if LocationService.shared.derivedSpeedKmh >= 0,
                  Date().timeIntervalSince(LocationService.shared.derivedSpeedAt) < 6 {
            measuredSpeed = Double(min(200, LocationService.shared.derivedSpeedKmh))
        } else {
            measuredSpeed = 0
        }
        previousFix = l; tripMax = max(tripMax,Int(measuredSpeed))
        speed = Int(measuredSpeed)
        if l.course>=0,l.speed>0.3 {realHeading=l.course}
        let now = ProcessInfo.processInfo.systemUptime
        routeTolerance = MotorReroutePolicy.threshold(accuracy: l.horizontalAccuracy)
        // 0.16.2.220（M8）：tracker 已做小幅回退确认，这里直接采信其 progress，
        // 不再 max() 只进不退（GPS 前跳后剩余距离永久偏小）。
        if match.offset <= routeTolerance { progress = match.progress }
        let shouldReplan = reroutePolicy.observe(offset: match.offset, accuracy: l.horizontalAccuracy, now: now)
        if !rerouting {
            status=match.offset>routeTolerance ? "已偏离路线 · 距路线 \(Int(match.offset)) 米" : "\(route?.request.bicycle == true ? "非机动车" : "摩托车")导航 · 定位精度 \(Int(l.horizontalAccuracy)) 米"
            if match.offset<=routeTolerance,metadataSuspended,let r=route {
                metadataSuspended=false
                if Settings.shared.overseasNav { OverseasOsmMetadata.shared.load(r) }
                else { WebRouteMetadata.shared.load(r) }
            }
        }
        while nextVia < viaProgress.count && progress > viaProgress[nextVia]+40 { nextVia += 1 }
        render(point,off: match.offset)
        if shouldReplan, !rerouting { replan(point) }
    }
    private func replan(_ point: MotorPoint) {
        // 0.16.2.220（H4）：旧重算请求未结束禁止新一轮并发（watchdog 超时后
        // rerouting 已复位但底层请求可能还在收尾，靠 rerouteTask 是否存在把关；
        // finishReroute/超时路径都会清掉它）。
        guard running, !simulation, let route = route, rerouteTask == nil,
              let requestID = reroutePolicy.begin(now: ProcessInfo.processInfo.systemUptime) else { return }
        let generation = token
        replanStartedAt = ProcessInfo.processInfo.systemUptime
        rerouting = true
        status = "偏航，正在重新规划\(route.request.bicycle ? "非机动车" : "摩托车")路线…"
        WebRouteMetadata.shared.stop(); OverseasOsmMetadata.shared.stop(); metadataSuspended = true; BleLink.shared.send("#y,1")
        var request = route.request; request.start = point; request.vias = Array(request.vias.dropFirst(nextVia))
        rerouteTask = Task { @MainActor [weak self] in
            defer { if self?.token == generation { self?.rerouteTask = nil } }
            guard let self = self, self.running, self.token == generation, self.reroutePolicy.pending == requestID, !Task.isCancelled else { return }
            do {
                let routes = try await MotorRoutes.load(request)
                guard self.running, self.token == generation, self.reroutePolicy.pending == requestID else { return }
                if self.reroutePolicy.expired(now: ProcessInfo.processInfo.systemUptime) != nil {
                    throw AmapShare.Fail("重算请求超时")
                }
                guard let new = routes.first else { throw AmapShare.Fail("重算无可用路线") }
                self.route = new; self.cum = new.cum; self.progress = 0; self.stepIndex = 0; self.nextVia = 0
                self.tracker = MotorRouteTracker(new.points); self.confirmedArrival = false
                self.lastFix = nil; self.previousFix = nil; self.metadataSuspended = false
                self.viaProgress = new.request.vias.map { v in self.nearestAlong(v) }
                MapFeeder.shared.prepareRoute(key: new.id.uuidString, coords: new.coords)
                self.status = "路线已重新规划"
                if Settings.shared.overseasNav { OverseasOsmMetadata.shared.load(new) }
                else { WebRouteMetadata.shared.load(new) }
                self.finishReroute(requestID, success: true)
            } catch {
                if self.token == generation, self.reroutePolicy.pending == requestID {
                    // 取消（watchdog 超时/会话结束）不报「重算失败」吓用户
                    if !(error is CancellationError) {
                        self.status = "重算失败，保留原路线：\(error.localizedDescription)"
                    }
                    self.finishReroute(requestID, success: false)
                }
            }
        }
    }
    private func finishReroute(_ id: UUID, success: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard reroutePolicy.finish(id, now: now, success: success) else { return }
        rerouting = false; BleLink.shared.send("#y,0")
        // 0.16.2.220（H4）：不在这里清 rerouteTask——watchdog 超时取消后底层
        // 请求可能还在收尾，Task 自己结束时才清，期间 replan 不并发新请求。
    }
    private func nearestAlong(_ p: MotorPoint) -> Double {
        guard let route = route else { return 0 }
        let index = route.points.indices.min { NaviBridge.distM(p.lat,p.lng,route.points[$0].lat,route.points[$0].lng) < NaviBridge.distM(p.lat,p.lng,route.points[$1].lat,route.points[$1].lng) } ?? 0
        return cum[index]
    }
    private func render(_ p: MotorPoint, off: Double) {
        guard running, let route = route else { return }
        position = p
        while stepIndex < route.steps.count-1 && progress+2 >= cum[route.steps[stepIndex].end] { stepIndex += 1 }
        while stepIndex > 0 && progress+2 < cum[route.steps[stepIndex-1].end] { stepIndex -= 1 }   // 0.16.2.220（M8）：progress 回退时 step 同步退
        if currentStepIndex != stepIndex { currentStepIndex = stepIndex }
        let step = route.steps[stepIndex]
        let fraction=min(1,max(0,(cum[step.end]-progress)/max(0.001,cum[step.end]-cum[min(step.start,step.end)])))
        let distance=step.distance>0 ? Int((Double(step.distance)*fraction).rounded()) : max(0,Int(cum[step.end]-progress))
        remaining=route.steps.contains(where:{$0.distance>0}) ? distance+route.steps.dropFirst(stepIndex+1).reduce(0){$0+max(0,$1.distance)} : max(0,Int((cum.last ?? 0)-progress))
        turnMetres=distance;turnDirection=step.dir
        if simulation { tripMeters = progress; tripMax = max(tripMax,speed) }
        instruction = step.instruction.isEmpty ? step.road : step.instruction
        currentRoad = step.road
        // 0.16.2.186：下一个转向预告（海外 Apple Maps 风格「之后」条）
        if stepIndex + 1 < route.steps.count {
            let nextStep = route.steps[stepIndex + 1]
            nextInstruction = nextStep.instruction.isEmpty ? nextStep.road : nextStep.instruction
            let endIdx = min(cum.count - 1, max(0, nextStep.end))
            nextTurnMetres = max(0, Int(cum[endIdx] - progress))
        } else { nextInstruction = ""; nextTurnMetres = 0 }
        let ahead = at(min(cum.last ?? 0,progress+20))
        let geometryHeading = atan2((ahead.lng-p.lng)*cos(p.lat * .pi/180),ahead.lat-p.lat)*180 / .pi
        let heading = simulation ? geometryHeading : (realHeading ?? geometryHeading)
        headingDegrees = heading
        if fitnessCyclingActive {
            CyclingSession.shared.ingestRouteTelemetry(speedKmh: Double(speed), progressM: progress, paused: paused, simulated: simulation, lat: p.lat, lng: p.lng, heading: heading)
        }
        // 0.16.2.199：海外/模拟 4Hz 渲染节流 BLE 下发（去重 + 位置 2Hz），防止高并发大包传输期间撑爆圆屏内部堆导致重启
        let nowUptime = ProcessInfo.processInfo.systemUptime
        if !simulation || (nowUptime - lastMapFeedAt) >= 0.50 {
            lastMapFeedAt = nowUptime
            MapFeeder.shared.onLocation(lat: p.lat, lng: p.lng, bearing: heading, kmh: speed)
        }
        let overseas = Settings.shared.overseasNav
        let osm = OverseasOsmMetadata.shared
        let routeKey = overseas && osm.revision > 0 ? "\(route.id.uuidString)-osm\(osm.revision)" : route.id.uuidString
        let cappedLights = overseas ? Array(osm.lightCoords.prefix(200)) : []
        _ = MapFeeder.shared.onRoute(key: routeKey, coords: route.coords, lights: cappedLights)
        // 0.16.2.214：Google Routes v2 实时路况分段 → 圆屏 #u 绿/黄/红拥堵彩线
        if overseas {
            var tm = "#u"
            // 0.16.2.220（M2）：按 BLE 实际可写长度截断（优先保留前方路段，
            // trafficSegments 本就按沿程升序），不再写死 480 字符超 MTU 被截断丢弃
            let uCap = max(60, min(480, BleLink.shared.maxWrite - 8))
            for sg in route.trafficSegments {
                let part = ",\(sg.startM),\(sg.endM),\(sg.status)"
                if tm.utf8.count + part.utf8.count > uCap { break }
                tm += part
            }
            if tm != lastBleTraffic { lastBleTraffic = tm; BleLink.shared.send(tm) }
        }
        let spdMsg = "#v,\(speed)"
        if spdMsg != lastBleSpeed { lastBleSpeed = spdMsg; BleLink.shared.send(spdMsg) }
        if lastBleWeak != "#x,0" { lastBleWeak = "#x,0"; BleLink.shared.send("#x,0") }
        if overseas {
            osm.push(route: route, progress: progress, fresh: off <= routeTolerance && !rerouting, speed: speed, turnDir: step.dir, turnDist: distance)
        } else {
            WebRouteMetadata.shared.push(route:route,progress:progress,fresh:off<=routeTolerance && !rerouting,speed:speed)
        }
        if off <= routeTolerance {
            let turnMsg = "\(step.dir),\(distance)"
            if turnMsg != lastBleTurn { lastBleTurn = turnMsg; BleLink.shared.send(turnMsg) }
        }
        // 0.16.2.199：恢复圆屏底部胶囊上方路名（走 TextImage.send 防被 "C" 清掉），
        // 且距下个路口 <= 500m 时切换为「进入 XX路」，其余时候显示当前行驶路名。
        let nextRoadName = (stepIndex + 1 < route.steps.count) ? route.steps[stepIndex + 1].road : ""
        let bannerRoad: String
        if distance > 0 && distance <= 500 && !nextRoadName.isEmpty {
            bannerRoad = "进入 \(nextRoadName)"
        } else if !step.road.isEmpty {
            bannerRoad = step.road
        } else if !nextRoadName.isEmpty {
            bannerRoad = "进入 \(nextRoadName)"
        } else {
            bannerRoad = step.instruction
        }
        let glassTheme = Settings.shared.theme == 16 || Settings.shared.theme == 17
        if roadSent != bannerRoad && !bannerRoad.isEmpty {
            roadSent = bannerRoad
            if glassTheme {
                TextImage.send(slot: 0, bannerRoad, maxW: 300, size: 36, minSize: 26)
            } else {
                TextImage.send(slot: 0, bannerRoad, maxW: 290, size: 26, minSize: 18)
            }
        }
        let seconds = route.steps.contains(where:{$0.duration>0}) ? Int(Double(step.duration)*fraction)+route.steps.dropFirst(stepIndex+1).reduce(0){$0+max(0,$1.duration)} : Int(Double(route.seconds)*Double(remaining)/max(1,Double(route.totalMeters)))
        remainingSeconds=seconds
        let formatter = DateFormatter(); formatter.dateFormat = "HHmm"
        let eta = formatter.string(from: Date().addingTimeInterval(Double(seconds)))
        let remainLights = overseas ? osm.remainingLights(after: progress) : 0
        let rm = remaining >= 1000 ? (remaining + 50) / 100 * 100 : remaining
        let tripMsg = "#e,\(rm),\(eta),\(remainLights)"
        if tripMsg != lastBleTrip { lastBleTrip = tripMsg; BleLink.shared.send(tripMsg) }
        let footer = "\(NaviBridge.distText(remaining)) · \(eta.prefix(2)):\(eta.suffix(2))到达"
        if footer != footerSent {
            footerSent = footer
            TextImage.send(slot: 1, footer, maxW: 240, size: 19, minSize: 15)
        }
        if Settings.shared.overseasNav {
            // 0.16.2.186：海外三档播报（500/180/50），国内独立导航维持原有逐百米逻辑不动
            let tier = distance > 180 ? 500 : (distance > 50 ? 180 : 50)
            if off <= 60, distance <= tier, announced != "\(stepIndex)-\(tier)" {
                announced = "\(stepIndex)-\(tier)"
                Speech.shared.speak(tier == 50 ? "现在，\(instruction)" : "前方\(tier)米，\(instruction)")
            }
        } else if off <= 60, announced != "\(stepIndex)-\(distance/100)", distance <= 500 {
            announced = "\(stepIndex)-\(distance/100)"; Speech.shared.speak("前方\(distance)米，\(instruction)")
        }
        let end = route.points.last!
        // Destination-ahead text never completes a trip. Require final progress AND physical proximity.
        if confirmedArrival && MotorArrival.confirmed(remaining: remaining, offset: off, endpointDistance: NaviBridge.distM(p.lat,p.lng,end.lat,end.lng)) {
            let meters = Int(tripMeters), minutes = max(1,Int(Date().timeIntervalSince(startedAt)/60)), maximum = tripMax
            stop(sendCancel:false); arrived = true; status = "已到达"
            BleLink.shared.send("#O\(meters)/\(minutes)/\(maximum)"); BleLink.shared.send("A,0")
            Speech.shared.speak("已到达目的地")
            // 0.16.2.13：到达后不自动发 C；圆屏等 OK，手机「返回首页」再清屏
        }
    }
}

final class MotorBrowser: NSObject, ObservableObject, WKNavigationDelegate {
    @Published var address = "https://www.amap.com/ssr/dir?type=4"
    @Published var status = ""
    let web: WKWebView
    override init() {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .default()
        web = WKWebView(frame: .zero,configuration: config)
        super.init(); web.customUserAgent = MotorRoutes.ua; web.navigationDelegate = self
        web.load(URLRequest(url: URL(string: address)!))
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { address = webView.url?.absoluteString ?? address }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { status = error.localizedDescription }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let u = navigationAction.request.url, u.scheme == "https", let host = u.host, host == "amap.com" || host.hasSuffix(".amap.com") || host == "aliyun.com" || host.hasSuffix(".aliyun.com") else {
            status = "此页面试图打开外部应用或其他网站，请在高德网页完成路线规划"; decisionHandler(.cancel); return
        }
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request); decisionHandler(.cancel) } else { decisionHandler(.allow) }
    }
}
struct MotorBrowserView: UIViewRepresentable {
    let browser: MotorBrowser
    func makeUIView(context: Context) -> WKWebView { browser.web }
    func updateUIView(_ uiView: WKWebView,context: Context) {}
}
struct MotorMap: UIViewRepresentable {
    let route: MotorRoute
    let position: MotorPoint?
    let overview: Bool
    /// 车头向上：航向（度）；跟随时旋转地图
    var heading: Double = 0
    /// false 时用户已手动缩放/拖动，暂停跟车（由上层在空闲后恢复）
    var follow: Bool = true
    var onUserCameraChange: (() -> Void)? = nil

    func makeCoordinator() -> MotorMapCoordinator {
        let c = MotorMapCoordinator()
        c.onUserCameraChange = onUserCameraChange
        return c
    }
    func makeUIView(context: Context) -> MAMapView {
        let map = MAMapView(frame: .zero)
        map.mapType = Settings.shared.paletteNight ? .standardNight : .standard
        map.delegate = context.coordinator.asDelegate
        map.showsCompass = false
        map.isRotateEnabled = true
        return map
    }
    func updateUIView(_ map: MAMapView, context: Context) {
        context.coordinator.onUserCameraChange = onUserCameraChange
        map.mapType = Settings.shared.paletteNight ? .standardNight : .standard
        let key = route.id.uuidString + "-\(overview)"
        if context.coordinator.key != key {
            context.coordinator.key = key
            if let old = map.overlays, !old.isEmpty { map.removeOverlays(old) }
            var coords = route.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) }
            if let line = MAPolyline(coordinates: &coords, count: UInt(coords.count)) {
                line.title = "sel"; map.addOverlays([line])
                if overview {
                    context.coordinator.programmatic = true
                    map.rotationDegree = 0
                    map.showOverlays([line], edgePadding: .init(top: 40, left: 30, bottom: 120, right: 30), animated: false)
                    context.coordinator.programmatic = false
                }
            }
        }
        if let p = position, !overview, follow {
            context.coordinator.programmatic = true
            let coord = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng)
            map.setCenter(coord, animated: false)
            // 车头向上：航向为顺时针，MAMapView.rotationDegree 逆时针为正 → 取负
            // 用属性赋值（避免 duration=0 的 setRotationDegree 在部分 SDK 组合下异常）
            let course = ((heading.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
            let rot = CGFloat(-course)
            let cur = Double(map.rotationDegree)
            let delta = abs(((cur - Double(rot) + 540).truncatingRemainder(dividingBy: 360)) - 180)
            if delta > 1 {
                map.rotationDegree = rot
            }
            if abs(map.zoomLevel - 17) > 0.15 {
                map.setZoomLevel(17, animated: false)
            }
            context.coordinator.programmatic = false
        }
        let pins = (map.annotations ?? []).filter { !($0 is MAUserLocation) }
        if !pins.isEmpty { map.removeAnnotations(pins) }
        if let p = position {
            let pin = MAPointAnnotation()
            pin.coordinate = .init(latitude: p.lat, longitude: p.lng)
            pin.title = "当前位置"
            map.addAnnotation(pin)
        }
    }
}

/// MotorMap 专用：继承路线画线代理，并侦测用户捏合/拖动以暂停跟车
final class MotorMapCoordinator: RouteMapDelegate {
    var programmatic = false
    var onUserCameraChange: (() -> Void)?

    // 只用带 wasUserAction 的回调，避免 setCenter/setRotation 异步 region 回调误打断跟车
    @objc(mapView:mapDidZoomByUser:)
    func mapDidZoom(_ mapView: MAMapView!, wasUserAction: Bool) {
        guard wasUserAction, !programmatic else { return }
        onUserCameraChange?()
    }

    @objc(mapView:mapDidMoveByUser:)
    func mapDidMove(_ mapView: MAMapView!, wasUserAction: Bool) {
        guard wasUserAction, !programmatic else { return }
        onUserCameraChange?()
    }
}
/// 海外导航的手机地图。
/// 高德 `MAMapView` 只有中国底图，境外路线会画在一张空白图上；
/// 这里改用系统 MapKit（全球可用、WGS-84），圆屏仍由 `OverseasRaster` 出图。
/// 0.16.2.189：海外导航地图组件（首页预览 + 导航全屏共用）。
/// Google 源 + 有 Key：GMSMapView 真 Google 底图（**不降级**——0.16.2.188 的 8s 瓦片 watchdog
/// 在瓦片走缓存时收不到 didFinishTileRendering 回调会误判，用户拍板取消降级）。
/// Apple 源：MKMapView（0.16.2.186 的 Apple Maps 风格 3D 跟车）。国内导航 MotorMap 一行不动。
struct OverseasMotorMap: UIViewRepresentable {
    let route: MotorRoute
    let position: MotorPoint?
    let overview: Bool
    /// 车头向上：航向（度，正北 0，顺时针）
    var heading: Double = 0
    var follow: Bool = true
    var onUserCameraChange: (() -> Void)? = nil
    /// 0.16.2.186：Apple Maps 风格——蓝色路线 + 跟车 3D 视角（仅海外导航页传入）
    var appleStyle: Bool = false

    static var apiKeyRegistered = false

    /// Google 源 + 填了 Key 才走 GMSMapView；其余一律 MapKit。
    private static func wantsGoogle() -> Bool {
        Settings.shared.overseasProvider == .google && !Settings.shared.googleKeyInUse.isEmpty
    }

    func makeCoordinator() -> OverseasMotorMapCoordinator {
        let c = OverseasMotorMapCoordinator()
        c.onUserCameraChange = onUserCameraChange
        c.appleStyle = appleStyle
        return c
    }

    func makeUIView(context: Context) -> UIView {
        let c = context.coordinator
        c.onUserCameraChange = onUserCameraChange
        c.appleStyle = appleStyle
        let container = UIView(frame: .zero)
        if Self.wantsGoogle() {
            c.installGoogle(in: container)
        } else {
            c.installApple(in: container)
        }
        return container
    }

    func updateUIView(_ view: UIView, context: Context) {
        let c = context.coordinator
        c.onUserCameraChange = onUserCameraChange
        c.appleStyle = appleStyle
        let wantGoogle = Self.wantsGoogle()
        if wantGoogle && !c.usingGoogle {
            c.switchProvider(toGoogle: true, in: view)
        } else if !wantGoogle && c.usingGoogle {
            c.switchProvider(toGoogle: false, in: view)
        }
        let st = OverseasMotorMapCoordinator.OverseasMapState(
            route: route, position: position, overview: overview,
            heading: heading, follow: follow, appleStyle: appleStyle,
            night: Settings.shared.paletteNight)
        c.apply(st)
    }
}

final class OverseasMotorMapCoordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate, GMSMapViewDelegate {
    struct OverseasMapState {
        let route: MotorRoute
        let position: MotorPoint?
        let overview: Bool
        let heading: Double
        let follow: Bool
        let appleStyle: Bool
        let night: Bool
    }

    var onUserCameraChange: (() -> Void)?
    var programmatic = false
    var appleStyle = false
    var usingGoogle: Bool { gmsMap != nil }
    private weak var mkMap: MKMapView?
    private weak var gmsMap: GMSMapView?
    private weak var container: UIView?
    private var state: OverseasMapState?
    private var routeKey: String?
    private var didFitOverview = false
    // GMS 图元（与 MK overlay/annotation 等价）
    private var gRoute: GMSPolyline?
    private var gStart: GMSMarker?
    private var gEnd: GMSMarker?
    private var gVias: [GMSMarker] = []
    private var gCurrent: GMSMarker?

    // MARK: - 安装

    func switchProvider(toGoogle: Bool, in container: UIView) {
        mkMap?.removeFromSuperview(); mkMap = nil
        gmsMap?.removeFromSuperview(); gmsMap = nil
        gRoute = nil; gStart = nil; gEnd = nil; gVias.removeAll(); gCurrent = nil
        routeKey = nil; didFitOverview = false
        if toGoogle { installGoogle(in: container) } else { installApple(in: container) }
    }

    func installApple(in container: UIView) {
        self.container = container
        let map = MKMapView(frame: container.bounds)
        map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        map.delegate = self
        map.isZoomEnabled = true
        map.isScrollEnabled = true
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsCompass = false
        map.showsScale = false
        map.showsTraffic = true
        map.showsBuildings = true
        if #available(iOS 16.0, *) {
            let cfg = MKStandardMapConfiguration(elevationStyle: .realistic)
            cfg.showsTraffic = true
            cfg.pointOfInterestFilter = .excludingAll
            map.preferredConfiguration = cfg
        }
        map.showsUserLocation = false
        map.pointOfInterestFilter = .excludingAll
        map.overrideUserInterfaceStyle = Settings.shared.paletteNight ? .dark : .light
        attach(to: map)
        container.addSubview(map)
        self.mkMap = map
    }

    /// 0.16.2.188：Google 源装 GMSMapView。
    /// 0.16.2.189：取消 8s 瓦片 watchdog 降级——瓦片走缓存时 didFinishTileRendering
    /// 永不回调，会误判降级（实测导航一会儿后跳苹果图）。Key 失效/断网时底图灰白块，
    /// 路线车标仍画着，用户接受此代价。
    func installGoogle(in container: UIView) {
        self.container = container
        if !OverseasMotorMap.apiKeyRegistered {
            GMSServices.provideAPIKey(Settings.shared.googleKeyInUse)
            OverseasMotorMap.apiKeyRegistered = true
        }
        let map = GMSMapView(frame: container.bounds)
        map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        map.delegate = self
        map.settings.compassButton = false
        map.settings.myLocationButton = false
        map.settings.scrollGestures = true
        map.settings.zoomGestures = true
        map.settings.rotateGestures = false
        map.settings.tiltGestures = false
        map.isTrafficEnabled = true
        map.isBuildingsEnabled = true
        applyNightStyle(map)
        container.addSubview(map)
        self.gmsMap = map
    }

    private func applyNightStyle(_ map: GMSMapView) {
        guard Settings.shared.paletteNight else { return }
        let json = "[{\"elementType\":\"geometry\",\"stylers\":[{\"color\":\"#242f3e\"}]},{\"featureType\":\"poi\",\"stylers\":[{\"visibility\":\"off\"}]},{\"featureType\":\"transit\",\"stylers\":[{\"visibility\":\"off\"}]},{\"featureType\":\"road\",\"elementType\":\"geometry\",\"stylers\":[{\"color\":\"#38414e\"}]},{\"featureType\":\"road\",\"elementType\":\"labels.text.fill\",\"stylers\":[{\"color\":\"#9ca5b3\"}]}]"
        map.mapStyle = try? GMSMapStyle(jsonString: json)
    }

    // MARK: - 状态应用（两个后端统一入口）

    func apply(_ st: OverseasMapState) {
        state = st
        appleStyle = st.appleStyle
        if let map = gmsMap {
            applyGoogle(st, map: map)
        } else if let map = mkMap {
            applyApple(st, map: map)
        }
    }

    // MARK: - Apple 后端（原 MKMapView 逻辑，一行不动搬过来）

    private func applyApple(_ st: OverseasMapState, map: MKMapView) {
        map.overrideUserInterfaceStyle = st.night ? .dark : .light

        let key = st.route.id.uuidString
        if routeKey != key {
            routeKey = key
            didFitOverview = false
            map.removeOverlays(map.overlays)
            map.removeAnnotations(map.annotations.filter { !($0 is MKUserLocation) })
            var coords = st.route.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) }
            if coords.count >= 2 {
                let line = MKPolyline(coordinates: &coords, count: coords.count)
                line.title = "route"
                map.addOverlay(line)
            }
            if let first = coords.first {
                let a = MKPointAnnotation(); a.coordinate = first; a.title = "起"; map.addAnnotation(a)
            }
            for (idx, via) in st.route.request.vias.enumerated() where MotorRequest.valid(via.lat, via.lng) {
                let a = MKPointAnnotation()
                a.coordinate = CLLocationCoordinate2D(latitude: via.lat, longitude: via.lng)
                a.title = "经\(idx + 1)"
                map.addAnnotation(a)
            }
            if let last = coords.last {
                let a = MKPointAnnotation(); a.coordinate = last; a.title = "终"; map.addAnnotation(a)
            }
        }

        // 当前位置标记：只替换这一枚，起终点保留。
        map.removeAnnotations(map.annotations.compactMap { $0 as? MKPointAnnotation }.filter { $0.title == "当前位置" })
        if let p = st.position, MotorRequest.valid(p.lat, p.lng) {
            let pin = MKPointAnnotation()
            pin.coordinate = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng)
            pin.title = "当前位置"
            map.addAnnotation(pin)
        }

        if st.overview {
            if !didFitOverview, let line = map.overlays.first as? MKPolyline {
                didFitOverview = true
                programmatic = true
                map.setVisibleMapRect(line.boundingMapRect,
                                      edgePadding: UIEdgeInsets(top: 40, left: 30, bottom: 120, right: 30),
                                      animated: false)
                programmatic = false
            }
        } else if let p = st.position, st.follow, MotorRequest.valid(p.lat, p.lng) {
            programmatic = true
            // 回到跟随后允许下一次「看全程」重新取景。
            didFitOverview = false
            let course = ((st.heading.truncatingRemainder(dividingBy: 360)) + 360)
                .truncatingRemainder(dividingBy: 360)
            // Apple Maps 风格：更近的相机 + 俯仰 55°（3D 跟车透视）；默认保持原平面跟车。
            let dist: CLLocationDistance = appleStyle ? 480 : 900
            let pitch: CGFloat = appleStyle ? 55 : 0
            let camera = MKMapCamera(
                lookingAtCenter: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng),
                fromDistance: dist, pitch: pitch, heading: course)
            map.setCamera(camera, animated: false)
            programmatic = false
        }
    }

    // MARK: - Google 后端（0.16.2.188）

    private func applyGoogle(_ st: OverseasMapState, map: GMSMapView) {
        let key = st.route.id.uuidString
        if routeKey != key {
            routeKey = key
            didFitOverview = false
            clearGoogleFigures()
            let path = GMSMutablePath()
            for p in st.route.points { path.add(CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng)) }
            if path.count() >= 2 {
                let line = GMSPolyline(path: path)
                line.strokeColor = st.night
                    ? UIColor(red: 0.25, green: 0.62, blue: 1.0, alpha: 1)
                    : UIColor(red: 0.05, green: 0.45, blue: 0.95, alpha: 1)
                line.strokeWidth = 8
                line.map = map
                gRoute = line
            }
            if let first = st.route.points.first, MotorRequest.valid(first.lat, first.lng) {
                let m = GMSMarker(position: CLLocationCoordinate2D(latitude: first.lat, longitude: first.lng))
                m.icon = OverseasMotorMap.dot(color: .systemGreen, size: 10)
                m.map = map
                gStart = m
            }
            for (idx, via) in st.route.request.vias.enumerated() where MotorRequest.valid(via.lat, via.lng) {
                let m = GMSMarker(position: CLLocationCoordinate2D(latitude: via.lat, longitude: via.lng))
                m.icon = OverseasMotorMap.viaDot(index: idx + 1)
                m.groundAnchor = CGPoint(x: 0.5, y: 0.5)
                m.map = map
                gVias.append(m)
            }
            if let last = st.route.points.last, MotorRequest.valid(last.lat, last.lng) {
                let m = GMSMarker(position: CLLocationCoordinate2D(latitude: last.lat, longitude: last.lng))
                m.icon = OverseasMotorMap.dot(color: .systemRed, size: 10)
                m.map = map
                gEnd = m
            }
        }

        // 当前位置标记：只保留一枚，随帧更新。
        gCurrent?.map = nil
        gCurrent = nil
        if let p = st.position, MotorRequest.valid(p.lat, p.lng) {
            let m = GMSMarker(position: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng))
            m.icon = OverseasMotorMap.dot(color: UIColor(red: 0.12, green: 0.55, blue: 1, alpha: 1), size: 16)
            m.map = map
            gCurrent = m
        }

        if st.overview {
            if !didFitOverview, let path = gRoute?.path {
                didFitOverview = true
                programmatic = true
                map.moveCamera(GMSCameraUpdate.fit(GMSCoordinateBounds(path: path), withPadding: 60))
                programmatic = false
            }
        } else if let p = st.position, st.follow, MotorRequest.valid(p.lat, p.lng) {
            programmatic = true
            didFitOverview = false
            let course = ((st.heading.truncatingRemainder(dividingBy: 360)) + 360)
                .truncatingRemainder(dividingBy: 360)
            // Apple Maps 风格的 3D 跟车 → viewingAngle 55 + zoom 17；默认平面跟车 → 0 + 15.5。
            let zoom: Float = appleStyle ? 17.0 : 15.5
            let angle: Double = appleStyle ? 55 : 0
            let cam = GMSCameraPosition(
                target: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng),
                zoom: zoom, bearing: course, viewingAngle: angle)
            map.animate(with: GMSCameraUpdate.setCamera(cam))
            programmatic = false
        }
    }

    private func clearGoogleFigures() {
        gRoute?.map = nil; gRoute = nil
        gStart?.map = nil; gStart = nil
        gEnd?.map = nil; gEnd = nil
        for m in gVias { m.map = nil }
        gVias.removeAll()
        gCurrent?.map = nil; gCurrent = nil
    }

    // MARK: - GMSMapViewDelegate

    /// 用户手势拖动/缩放 → 暂停跟随（与 MK 分支的 gestureRecognizer 等价）。
    func mapView(_ mapView: GMSMapView, willMove gesture: Bool) {
        if gesture, !programmatic { onUserCameraChange?() }
    }

    // MARK: - MK 手势（原逻辑保留）
    private weak var map: MKMapView?
    private var pan: UIPanGestureRecognizer?
    private var pinch: UIPinchGestureRecognizer?

    func attach(to map: MKMapView) {
        self.map = map
        let pan = UIPanGestureRecognizer(target: self, action: #selector(userGesture(_:)))
        pan.cancelsTouchesInView = false
        pan.delegate = self
        map.addGestureRecognizer(pan)
        self.pan = pan
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(userGesture(_:)))
        pinch.cancelsTouchesInView = false
        pinch.delegate = self
        map.addGestureRecognizer(pinch)
        self.pinch = pinch
    }

    @objc private func userGesture(_ g: UIGestureRecognizer) {
        guard g.state == .began, !programmatic else { return }
        onUserCameraChange?()
    }

    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        guard let polyline = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
        let r = MKPolylineRenderer(polyline: polyline)
        if appleStyle {
            r.strokeColor = Settings.shared.paletteNight
                ? UIColor(red: 0.25, green: 0.62, blue: 1.0, alpha: 1)
                : UIColor(red: 0.05, green: 0.45, blue: 0.95, alpha: 1)
            r.lineWidth = 8
        } else {
            r.strokeColor = Settings.shared.paletteNight
                ? UIColor(red: 0.36, green: 0.78, blue: 1.0, alpha: 1)
                : UIColor(red: 0.86, green: 0.12, blue: 0.44, alpha: 1)
            r.lineWidth = 6
        }
        r.lineCap = .round
        r.lineJoin = .round
        return r
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        if annotation is MKUserLocation { return nil }
        let title = (annotation.title ?? nil) ?? ""
        let current = title == "当前位置"
        if title.hasPrefix("经") {
            let idx = Int(title.dropFirst()) ?? 1
            let id = "ov-via-\(idx)"
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: id)
            v.annotation = annotation
            v.image = OverseasMotorMap.viaDot(index: idx)
            v.centerOffset = .zero
            v.canShowCallout = false
            v.displayPriority = .required
            return v
        }
        let id = current ? "ov-current" : (title == "起" ? "ov-start" : "ov-end")
        let v = mapView.dequeueReusableAnnotationView(withIdentifier: id)
            ?? MKAnnotationView(annotation: annotation, reuseIdentifier: id)
        v.annotation = annotation
        let color: UIColor = current ? UIColor(red: 0.12, green: 0.55, blue: 1, alpha: 1)
            : (title == "起" ? .systemGreen : .systemRed)
        v.image = OverseasMotorMap.dot(color: color, size: current ? 16 : 10)
        v.centerOffset = .zero
        v.canShowCallout = false
        v.displayPriority = current ? .required : .defaultLow
        return v
    }
}

private extension OverseasMotorMap {
    static func dot(color: UIColor, size: CGFloat) -> UIImage {
        let d = max(2, size)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: d + 4, height: d + 4))
        return renderer.image { ctx in
            let c = ctx.cgContext
            c.setFillColor(color.cgColor)
            c.fillEllipse(in: CGRect(x: 2, y: 2, width: d, height: d))
            c.setStrokeColor(UIColor.white.withAlphaComponent(0.9).cgColor)
            c.setLineWidth(1.5)
            c.strokeEllipse(in: CGRect(x: 2, y: 2, width: d, height: d))
        }
    }

    static func viaDot(index: Int) -> UIImage {
        let d: CGFloat = 22
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: d + 4, height: d + 4))
        return renderer.image { ctx in
            let c = ctx.cgContext
            let rect = CGRect(x: 2, y: 2, width: d, height: d)
            c.setFillColor(UIColor(red: 0.08, green: 0.72, blue: 0.88, alpha: 1).cgColor)
            c.fillEllipse(in: rect)
            c.setStrokeColor(UIColor.white.cgColor)
            c.setLineWidth(2)
            c.strokeEllipse(in: rect)
            let label = "经\(index)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 9.5, weight: .bold),
                .foregroundColor: UIColor.white
            ]
            let sz = label.size(withAttributes: attrs)
            label.draw(at: CGPoint(x: rect.midX - sz.width / 2, y: rect.midY - sz.height / 2), withAttributes: attrs)
        }
    }
}

struct WebMotorView: View {
    @ObservedObject var guide=WebMotorSession.shared
    var mode: IndependentMode = .motorcycle
    var forFitnessCycling: Bool = false
    var body: some View {
        Group {
            if guide.running || guide.arrived { IndependentNavigationView() }
            else { IndependentPlannerView(mode: mode, forFitnessCycling: forFitnessCycling) }
        }
        .onAppear { WebMotorSession.viewPresented = true }
        .onDisappear {
            WebMotorSession.viewPresented = false
            if CyclingSession.shared.pendingFinishRide != nil && !CyclingSession.shared.showLiveScreen {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    CyclingSession.shared.presentFinishScreen()
                }
            }
        }
    }
}
