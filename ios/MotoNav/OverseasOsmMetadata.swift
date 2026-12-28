import Foundation

/// 0.16.2.195：海外导航沿线交通数据（OpenStreetMap Overpass API + 本地几何急弯检测）：
/// - 红绿灯坐标（highway=traffic_signals）→ 传入 MapFeeder.onRoute(lights:) + #g 300m 距离提示 + #e 剩余个数
/// - 测速电子眼（highway=speed_camera）→ #c icon 2 + #k 限速距离提醒
/// - 闯红灯拍照（enforcement=traffic_signals）→ #c icon 3
/// - 收费站（barrier=toll_booth）→ #c icon 11
/// - 铁路道口 / 危险警示（railway=level_crossing / hazard=*）→ #c icon 25 / 23 / 16
/// - 道路限速（way[maxspeed]，自动兼容 km/h 与 mph）→ #k 当前路段限速牌与超速警示
/// - 急转弯（纯几何曲率自动检测，离线 100% 生效）→ #c icon 16
/// 完全免费免 Key，后台异步查询、绝不阻塞算路与发车；固件零改动，100% 复用国内 BLE 图标协议。
final class OverseasOsmMetadata: ObservableObject {
    static let shared = OverseasOsmMetadata()

    struct Facility {
        let point: MotorPoint
        let along: Double
        let speed: Int
        let icon: Int
    }
    struct Light {
        let point: MotorPoint
        let along: Double
    }
    struct SpeedZone {
        let along: Double
        let speed: Int
    }
    struct LaneZone {
        let along: Double
        let lanes: [Int]      // 圆屏 #j 背景编码 0..10
    }
    struct FuelStop {
        let along: Double
        let name: String
    }

    @Published private(set) var status = ""
    @Published private(set) var nextFuelText = ""
    @Published private(set) var revision = 0
    private(set) var lights: [Light] = []

    private var routeID: UUID?
    private var generation = UUID()
    // 0.16.2.220（审核 M5）：OSM 覆盖沿程终点 + 在途分段查询标记。
    // 旧版只查前 30km 且永不刷新，长途后半程 #g/#k/#j 全消失。
    private var coveredUntilM = 0.0
    private var segmentFetchInFlight = false
    private var activeRoute: MotorRoute?
    private var facilities: [Facility] = []
    private var speedZones: [SpeedZone] = []
    private var laneZones: [LaneZone] = []
    private var fuelStops: [FuelStop] = []
    private var task: URLSessionDataTask?
    private var lastMap = ""
    private var lastLimit = ""
    private var lastLightDist = ""
    private var lastLaneMsg = ""

    private let worker = DispatchQueue(label: "motonav.overseas-osm", qos: .utility)
    private static let endpoints = [
        "https://overpass-api.de/api/interpreter",
        "https://z.overpass-api.de/api/interpreter",
        "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
    ]

    var lightCoords: [(lat: Double, lng: Double)] {
        lights.map { ($0.point.lat, $0.point.lng) }
    }

    func remainingLights(after progress: Double) -> Int {
        lights.reduce(0) { $0 + ($1.along >= progress - 15 ? 1 : 0) }
    }

    func stop() {
        generation = UUID()
        routeID = nil
        activeRoute = nil
        coveredUntilM = 0
        segmentFetchInFlight = false
        task?.cancel(); task = nil
        lights = []
        facilities = []
        speedZones = []
        laneZones = []
        fuelStops = []
        status = ""
        nextFuelText = ""
        lastMap = ""; lastLimit = ""; lastLightDist = ""; lastLaneMsg = ""
        BleLink.shared.send("#c")
        BleLink.shared.send("#k")
        BleLink.shared.send("#g")
        BleLink.shared.send("#j")
    }

    func load(_ route: MotorRoute) {
        stop()
        guard Settings.shared.overseasNav, route.points.count >= 2 else { return }
        routeID = route.id
        activeRoute = route
        coveredUntilM = min(30_000, route.cum.last ?? 0)
        let token = generation

        // 1) 立即离线计算几何急弯（0 延迟、全球 100% 生效）
        let curves = Self.detectSharpCurves(route)
        facilities = curves
        status = curves.isEmpty ? "正在查询沿途 OSM 交通设施…" : "已识别 \(curves.count) 处急弯，正在查询 OSM 红绿灯/限速…"

        // 2) 异步发起单次 Overpass 走廊查询（失败静默保留几何急弯，不影响主导航）
        worker.async { [weak self] in
            guard let self else { return }
            guard let query = Self.buildOverpassQuery(route) else { return }
            self.fetchWithFallback(query: query, endpointIndex: 0, token: token, route: route, curves: curves)
        }
    }

    func push(route: MotorRoute, progress: Double, fresh: Bool, speed: Int, turnDir: String = "S", turnDist: Int = 9999) {
        guard Settings.shared.overseasNav, routeID == route.id else { return }
        let ok = fresh
        // 0.16.2.220（审核 M5）：接近覆盖末端（剩 <5km）且路线还有后段时，
        // 增量查询下一段 25km 并合并，长途后半程不再断数据。
        let totalM = route.cum.last ?? 0
        if ok, !segmentFetchInFlight, coveredUntilM > 0, coveredUntilM < totalM,
           progress > coveredUntilM - 5_000 {
            segmentFetchInFlight = true
            let fromM = max(0, coveredUntilM - 1_000)   // 与已覆盖段重叠 1km 防缺口
            let toM = min(totalM, coveredUntilM + 25_000)
            let token = generation
            worker.async { [weak self] in
                guard let self, let query = Self.buildOverpassQuery(route, fromM: fromM, toM: toM) else {
                    DispatchQueue.main.async { self?.segmentFetchInFlight = false }
                    return
                }
                self.fetchWithFallback(query: query, endpointIndex: 0, token: token, route: route,
                                       curves: [], segmentEndM: toM, merge: true)
            }
        }

        // 1) 前方 1000m 内最多 10 个设施（测速眼 / 闯红灯 / 收费站 / 铁路道口 / 危险警示 / 急弯）
        let visible = ok ? Array(facilities.filter { $0.along >= progress - 15 && $0.along - progress <= 1000 }.prefix(10)) : []
        var packet = "#c"
        if let f = MapFeeder.shared.frame, !visible.isEmpty {
            packet += ",\(f.id)"
            for c in visible {
                if let p = MapFeeder.shared.toFrame(c.point.lat, c.point.lng) {
                    packet += ",\(p.x),\(p.y),\(c.speed),\(c.icon)"
                }
            }
        }
        if packet != lastMap { lastMap = packet; BleLink.shared.send(packet) }

        // 2) 前方 300m 内最近红绿灯距离提示（#g）
        let nextLight = ok ? lights.first(where: { $0.along >= progress && $0.along - progress <= 300 }) : nil
        let gMsg: String
        if let nl = nextLight {
            let d = max(10, ((Int(nl.along - progress) + 5) / 10) * 10)
            gMsg = "#g,\(d)"
        } else {
            gMsg = "#g"
        }
        if gMsg != lastLightDist { lastLightDist = gMsg; BleLink.shared.send(gMsg) }

        // 3) 限速牌与超速警示（#k）：优先前方测速电子眼（500–1000m 动态提前量），其次当前路段 OSM 限速
        let camRange = min(1000.0, max(500.0, Double(speed) / 3.6 * 20.0))
        let nearestCam = ok ? visible.first(where: { $0.icon == 2 && $0.speed > 0 && $0.along >= progress && $0.along - progress <= camRange }) : nil
        let limitMsg: String
        if let cam = nearestCam {
            let d = max(0, ((Int(cam.along - progress) + 5) / 10) * 10)
            limitMsg = "#k,\(cam.speed),\(d)"
        } else if ok, let roadLimit = currentRoadLimit(at: progress), roadLimit > 0 {
            limitMsg = "#k,\(roadLimit),0"
        } else {
            limitMsg = "#k"
        }
        if limitMsg != lastLimit { lastLimit = limitMsg; BleLink.shared.send(limitMsg) }

        // 4) 0.16.2.215：OSM turn:lanes 优先映射圆屏 #j 车道条（前后 240m 内有效）；
        //    若该路口 OSM 未标 turn:lanes，临近转向 ≤350m 时按转向方向自动合成标准车道引导兜底
        let laneMsg: String
        if ok, let lz = currentLaneZone(at: progress), !lz.lanes.isEmpty {
            laneMsg = Self.encodeLanePacket(lz.lanes, turnDir: turnDir)
        } else if ok, turnDist > 0, turnDist <= 350, let synth = Self.syntheticLanes(for: turnDir) {
            laneMsg = synth
        } else {
            laneMsg = "#j"
        }
        if laneMsg != lastLaneMsg { lastLaneMsg = laneMsg; BleLink.shared.send(laneMsg) }

        // 5) 0.16.2.214：前方 3km 内最近沿途加油站提示
        let fuelText: String
        if ok, let f = fuelStops.first(where: { $0.along >= progress && $0.along - progress <= 3000 }) {
            let dm = Int((f.along - progress).rounded())
            let distStr = dm >= 1000 ? String(format: "%.1f km", Double(dm) / 1000.0) : "\(max(50, (dm / 50) * 50)) m"
            fuelText = f.name.isEmpty ? "前方 \(distStr) 有加油站" : "前方 \(distStr) 加油站 · \(f.name)"
        } else {
            fuelText = ""
        }
        if fuelText != nextFuelText { nextFuelText = fuelText }
    }

    private static func mergeLights(_ a: [Light], _ b: [Light]) -> [Light] {
        var out = a
        for item in b where !out.contains(where: { abs($0.along - item.along) < 35 }) { out.append(item) }
        return out.sorted { $0.along < $1.along }
    }
    private static func mergeFacilities(_ a: [Facility], _ b: [Facility]) -> [Facility] {
        var out = a
        for item in b where !out.contains(where: { $0.icon == item.icon && abs($0.along - item.along) < 60 }) { out.append(item) }
        return out.sorted { $0.along < $1.along }
    }

    private func currentLaneZone(at progress: Double) -> LaneZone? {
        // 0.16.2.220（审核 M6）：车道只取前方 240m 内最近的（旧版前后 ±240m，
        // 刚过路口还会显示上个路口的车道；方向归属见 parse 处的 forward 优先
        // 与 way 方向校验）。已通过的车道区（along < progress-15）不显示。
        var best: LaneZone?
        var bestDist = 240.0
        for z in laneZones {
            let d = z.along - progress
            if d >= -15 && d < bestDist { bestDist = d; best = z }
        }
        return best
    }

    /// 0.16.2.215：OSM 缺失 turn:lanes 标注时，临近路口 ≤350m 按下一转向合成标准车道指引（#j）
    private static func syntheticLanes(for dir: String) -> String? {
        switch dir {
        case "L": return encodeLanePacket([1, 0], turnDir: "L")          // [左(推荐), 直]
        case "SL": return encodeLanePacket([2, 0], turnDir: "SL")        // [直左(推荐), 直]
        case "R": return encodeLanePacket([0, 3], turnDir: "R")          // [直, 右(推荐)]
        case "SR": return encodeLanePacket([0, 4], turnDir: "SR")        // [直, 直右(推荐)]
        case "U": return encodeLanePacket([5, 0], turnDir: "U")          // [掉头(推荐), 直]
        default: return nil
        }
    }

    private static func encodeLanePacket(_ lanes: [Int], turnDir: String) -> String {
        let cap = min(lanes.count, 8)
        var sb = ""
        for i in 0..<cap {
            let b = lanes[i]
            let rec = laneMatches(code: b, dir: turnDir) ? b : 255
            sb += (0...14).contains(b) ? String(b, radix: 16) : "f"
            sb += (0...14).contains(rec) ? String(rec, radix: 16) : "f"
        }
        return sb.isEmpty ? "#j" : "#j,\(sb)"
    }

    private static func laneMatches(code: Int, dir: String) -> Bool {
        switch dir {
        case "L", "SL": return [1, 2, 6, 7, 10].contains(code)
        case "R", "SR": return [3, 4, 6, 7].contains(code)
        case "U": return [5, 9, 10, 1].contains(code)
        default: return [0, 2, 4, 7, 9].contains(code)
        }
    }

    private func currentRoadLimit(at progress: Double) -> Int? {
        // 0.16.2.220（审核 M6）：限速取 along ≤ progress 的最后一个（当前路段），
        // 旧版前后 ±350m 最近会在没到路口时提前显示下一路段限速。
        // 当前路段标注距今太远（>3km 无新标注）视为未知，不拿旧限速冒充。
        var current: SpeedZone?
        for z in speedZones where z.along <= progress + 15 {
            if current == nil || z.along > current!.along { current = z }
        }
        guard let current, progress - current.along <= 3_000 else { return nil }
        return current.speed
    }

    // MARK: - Overpass 网络请求与解析

    private func fetchWithFallback(query: String, endpointIndex: Int, token: UUID, route: MotorRoute, curves: [Facility],
                                   segmentEndM: Double = 30_000, merge: Bool = false) {
        guard endpointIndex < Self.endpoints.count,
              let url = URL(string: Self.endpoints[endpointIndex]) else {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.segmentFetchInFlight = false
                // 分段增量失败：覆盖终点小步推进避免每帧重试，5km 后再试
                if merge { self.coveredUntilM += 5_000 }
                self.status = curves.isEmpty ? "OSM 交通设施暂不可用" : "已识别 \(curves.count) 处急弯（OSM 查询超时）"
            }
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 45
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.setValue("MotoNav/0.16.2 (iOS)", forHTTPHeaderField: "User-Agent")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        req.httpBody = "data=\(encoded)".data(using: .utf8)

        let dataTask = URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self else { return }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard error == nil, code == 200, let data,
                  let parsed = Self.parseOverpassResponse(data, route: route) else {
                self.worker.async { [weak self] in
                    self?.fetchWithFallback(query: query, endpointIndex: endpointIndex + 1, token: token, route: route, curves: curves,
                                            segmentEndM: segmentEndM, merge: merge)
                }
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token, self.routeID == route.id else { return }
                if merge {
                    // 0.16.2.220（M5）：增量段合并（按沿程去重），覆盖终点推进
                    self.lights = Self.mergeLights(self.lights, parsed.lights)
                    self.facilities = Self.mergeFacilities(self.facilities, parsed.facilities)
                    self.speedZones = (self.speedZones + parsed.speedZones).sorted { $0.along < $1.along }
                    self.laneZones = (self.laneZones + parsed.laneZones).sorted { $0.along < $1.along }
                    self.fuelStops = (self.fuelStops + parsed.fuelStops).sorted { $0.along < $1.along }
                    self.coveredUntilM = max(self.coveredUntilM, segmentEndM)
                    self.segmentFetchInFlight = false
                } else {
                    self.lights = parsed.lights
                    self.facilities = (parsed.facilities + curves).sorted { $0.along < $1.along }
                    self.speedZones = parsed.speedZones
                    self.laneZones = parsed.laneZones
                    self.fuelStops = parsed.fuelStops
                    self.coveredUntilM = max(self.coveredUntilM, min(segmentEndM, route.cum.last ?? segmentEndM))
                }
                self.revision += 1
                self.status = "OSM：\(self.lights.count) 红绿灯 · \(self.facilities.count) 电子眼/警示 · \(self.speedZones.count) 限速 · \(self.laneZones.count) 车道 · \(self.fuelStops.count) 加油站"
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == token else { dataTask.cancel(); return }
            self.task = dataTask
            dataTask.resume()
        }
    }

    /// 0.16.2.215：改用 Overpass `around:45,<polyline>` 沿线走廊查询（前 15km 抽样 ~45 点），
    /// 彻底解决东京/纽约等超高密度城市矩形 bbox 命中数万节点导致 12s 超时、红绿灯与车道数据全空的问题！
    /// 0.16.2.216：走廊延长到 30km（15km 外抽样间距放大到 ≤900m，总点数 ≤190）；
    /// 超时放宽到 45s，避免长途路线后半程没有红绿灯/限速。
    /// 注意：输出模式必须保留 `body`——`out tags` 不带节点经纬度，解析会全部丢弃。
    /// 0.16.2.220（M5）：按沿程区间 [fromM, toM] 构建走廊查询，
    /// 首查 0–30km，接近覆盖末端时增量查下一段 25km 并合并。
    private static func buildOverpassQuery(_ route: MotorRoute, fromM: Double = 0, toM: Double = 30_000) -> String? {
        guard !route.points.isEmpty else { return nil }
        let cum = route.cum
        var sampled: [MotorPoint] = []
        var lastAlong = -1000.0
        for (i, p) in route.points.enumerated() {
            let along = (i < cum.count) ? cum[i] : 0
            if along < fromM { continue }
            if along > toM { break }
            // 近端 320m 一点（路口密度高），15km 外逐级放大到 900m，控制查询体长度。
            let rel = along - fromM
            let spacing = rel < 15_000 ? 320.0 : min(900.0, 320.0 * (1 + (rel - 15_000) / 5_000))
            if sampled.isEmpty || (along - lastAlong) >= spacing {
                sampled.append(p)
                lastAlong = along
                if sampled.count >= 190 { break }
            }
        }
        // 区间终点补一个采样点，避免走廊在段尾缺口
        if let lastIdx = cum.lastIndex(where: { $0 <= toM }), lastIdx < route.points.count {
            let tail = route.points[lastIdx]
            if sampled.last.map({ RouteShape.metres($0, tail) > 50 }) ?? true {
                sampled.append(tail)
            }
        }
        guard !sampled.isEmpty else { return nil }
        let aroundPts = sampled.map { String(format: "%.5f,%.5f", $0.lat, $0.lng) }.joined(separator: ",")
        let corr = "around:45,\(aroundPts)"
        let fuelCorr = "around:110,\(aroundPts)"
        return """
        [out:json][timeout:45];
        (
          node["highway"="traffic_signals"](\(corr));
          node["highway"="speed_camera"](\(corr));
          node["enforcement"="traffic_signals"](\(corr));
          node["barrier"="toll_booth"](\(corr));
          node["railway"="level_crossing"](\(corr));
          node["hazard"](\(corr));
          node["amenity"="fuel"](\(fuelCorr));
          node["amenity"="school"](\(corr));
          way["maxspeed"](\(corr));
          way["turn:lanes"](\(corr));
          way["turn:lanes:forward"](\(corr));
          way["turn:lanes:backward"](\(corr));
          way["surface"~"^(gravel|dirt|unpaved|sand|mud|compacted)$"](\(corr));
        );
        out body center;
        """
    }

    private struct Parsed {
        let lights: [Light]
        let facilities: [Facility]
        let speedZones: [SpeedZone]
        let laneZones: [LaneZone]
        let fuelStops: [FuelStop]
    }

    private static func parseOverpassResponse(_ data: Data, route: MotorRoute) -> Parsed? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let elements = json["elements"] as? [[String: Any]] else { return nil }

        let pts = route.points
        let cum = route.cum
        guard pts.count >= 2, cum.count == pts.count else { return nil }

        // 0.16.2.220（审核 M6）：点到线段投影（旧版抽样点投影 along 误差 ±25m 以上，
        // 红绿灯被误杀/限速归属错位）。对全部线段做投影并带粗筛：
        // 先用经纬度包围盒快速跳过远段，长路线仍可控（解析在后台线程）。
        func project(_ lat: Double, _ lng: Double, maxDist: Double) -> Double? {
            let scale = cos(lat * .pi / 180) * 111320
            let latPad = (maxDist + 50) / 111320
            let lngPad = (maxDist + 50) / max(1, scale)
            var bestD = maxDist
            var bestAlong: Double?
            for i in 1..<pts.count {
                let a = pts[i - 1], b = pts[i]
                if max(a.lat, b.lat) < lat - latPad || min(a.lat, b.lat) > lat + latPad { continue }
                if max(a.lng, b.lng) < lng - lngPad || min(a.lng, b.lng) > lng + lngPad { continue }
                let ax = (a.lng - lng) * scale, ay = (a.lat - lat) * 111320
                let dx = (b.lng - a.lng) * scale, dy = (b.lat - a.lat) * 111320
                let len2 = dx * dx + dy * dy
                let t = len2 < 0.01 ? 0 : min(1, max(0, -(ax * dx + ay * dy) / len2))
                let d = hypot(ax + t * dx, ay + t * dy)
                if d < bestD {
                    bestD = d
                    bestAlong = cum[i - 1] + t * (cum[i] - cum[i - 1])
                }
            }
            return bestAlong
        }


        var lights: [Light] = []
        var facilities: [Facility] = []
        var speedZones: [SpeedZone] = []
        var laneZones: [LaneZone] = []
        var fuelStops: [FuelStop] = []

        for el in elements {
            guard let tags = el["tags"] as? [String: Any] else { continue }
            let type = el["type"] as? String ?? ""
            let lat: Double?
            let lng: Double?
            if type == "node" {
                lat = el["lat"] as? Double
                lng = el["lon"] as? Double
            } else if let center = el["center"] as? [String: Any] {
                lat = center["lat"] as? Double
                lng = center["lon"] as? Double
            } else {
                lat = nil; lng = nil
            }
            guard let la = lat, let lo = lng else { continue }

            let amenity = tags["amenity"] as? String ?? ""
            if amenity == "fuel", let along = project(la, lo, maxDist: 120) {
                let name = (tags["name"] as? String ?? tags["brand"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !fuelStops.contains(where: { abs($0.along - along) < 180 }) {
                    fuelStops.append(FuelStop(along: along, name: name))
                }
                continue
            }
            if amenity == "school", let along = project(la, lo, maxDist: 75) {
                if !facilities.contains(where: { $0.icon == 25 && abs($0.along - along) < 120 }) {
                    facilities.append(Facility(point: MotorPoint(lat: la, lng: lo), along: along, speed: 0, icon: 25))
                }
                continue
            }

            if type == "way" {
                if let rawMax = tags["maxspeed"] as? String, let kmh = parseMaxSpeed(rawMax),
                   let along = project(la, lo, maxDist: 65) {
                    speedZones.append(SpeedZone(along: along, speed: kmh))
                }
                // 0.16.2.220（审核 M6）：车道方向归属。turn:lanes:forward 是
                // way 绘制方向的车道；只有 backward 时是反方向车道，显示会左右
                // 镜像引导进错车道——直接不用。无方向后缀的 turn:lanes 在双向路
                // 上默认按 forward 解释（OSM 约定），保留但优先级最低。
                // 注：way 绘制方向与路线方向是否一致无 geometry 时无法确证，
                // 这是无 geom 输出下的保守取舍（宁可合成车道兜底，不镜像）。
                let forwardLanes = (tags["turn:lanes:forward"] as? String)
                    ?? (tags["turn:lanes:backward"] == nil ? (tags["turn:lanes"] as? String) : nil)
                if let rawLanes = forwardLanes,
                   let along = project(la, lo, maxDist: 55) {
                    let parsedLanes = parseTurnLanes(rawLanes)
                    if !parsedLanes.isEmpty {
                        laneZones.append(LaneZone(along: along, lanes: parsedLanes))
                    }
                }
                if let surf = tags["surface"] as? String, !surf.isEmpty,
                   let along = project(la, lo, maxDist: 50) {
                    if !facilities.contains(where: { $0.icon == 25 && abs($0.along - along) < 200 }) {
                        facilities.append(Facility(point: MotorPoint(lat: la, lng: lo), along: along, speed: 0, icon: 25))
                    }
                }
                continue
            }

            // Node 交通设施（距离路线 ≤ 30m）
            guard let along = project(la, lo, maxDist: 30) else { continue }
            let pt = MotorPoint(lat: la, lng: lo)
            let hw = tags["highway"] as? String ?? ""
            let enf = tags["enforcement"] as? String ?? ""
            let barrier = tags["barrier"] as? String ?? ""
            let rail = tags["railway"] as? String ?? ""
            let hazard = tags["hazard"] as? String ?? ""

            if hw == "traffic_signals" {
                if !lights.contains(where: { abs($0.along - along) < 35 }) {
                    lights.append(Light(point: pt, along: along))
                }
            } else if hw == "speed_camera" {
                let spd = parseMaxSpeed(tags["maxspeed"] as? String ?? "") ?? 0
                facilities.append(Facility(point: pt, along: along, speed: spd, icon: 2))
            } else if enf == "traffic_signals" {
                facilities.append(Facility(point: pt, along: along, speed: 0, icon: 3))
            } else if barrier == "toll_booth" {
                facilities.append(Facility(point: pt, along: along, speed: 0, icon: 11))
            } else if rail == "level_crossing" {
                facilities.append(Facility(point: pt, along: along, speed: 0, icon: 25))
            } else if !hazard.isEmpty {
                let icon: Int
                if hazard.contains("rock") { icon = 23 }
                else if hazard.contains("curve") || hazard.contains("bend") { icon = 16 }
                else { icon = 25 }
                facilities.append(Facility(point: pt, along: along, speed: 0, icon: icon))
            }
        }

        return Parsed(
            lights: lights.sorted { $0.along < $1.along },
            facilities: facilities.sorted { $0.along < $1.along },
            speedZones: speedZones.sorted { $0.along < $1.along },
            laneZones: laneZones.sorted { $0.along < $1.along },
            fuelStops: fuelStops.sorted { $0.along < $1.along }
        )
    }

    /// 0.16.2.214：把 OSM turn:lanes 字符串（如 "left|through|through;right"）解析为圆屏 #j 车道编码（0..10）
    static func parseTurnLanes(_ raw: String) -> [Int] {
        let parts = raw.lowercased().split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.count <= 8 else { return [] }
        var out: [Int] = []
        for p in parts {
            let tokens = Set(p.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) })
            let hasS = tokens.contains("through") || tokens.contains("none") || tokens.contains("")
            let hasL = tokens.contains("left") || tokens.contains("slight_left") || tokens.contains("sharp_left")
            let hasR = tokens.contains("right") || tokens.contains("slight_right") || tokens.contains("sharp_right")
            let hasU = tokens.contains("reverse")
            let code: Int
            if hasS && hasL && hasR { code = 7 }
            else if hasL && hasR { code = 6 }
            else if hasS && hasL { code = 2 }
            else if hasS && hasR { code = 4 }
            else if hasS && hasU { code = 9 }
            else if hasL && hasU { code = 10 }
            else if hasU { code = 5 }
            else if hasL { code = 1 }
            else if hasR { code = 3 }
            else { code = 0 }
            out.append(code)
        }
        return out
    }

    /// 解析 OSM maxspeed（支持 "50"、"60 km/h"、"30 mph"、"50;60" 等格式），返回 km/h。
    static func parseMaxSpeed(_ raw: String) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty, s != "none", s != "signals", s != "variable" else { return nil }
        let isMph = s.contains("mph")
        var numStr = ""
        for ch in s {
            if ch.isNumber { numStr.append(ch) }
            else if !numStr.isEmpty { break }
        }
        guard let val = Int(numStr), val >= 10, val <= 200 else { return nil }
        let kmh = isMph ? Int((Double(val) * 1.60934).rounded()) : val
        return max(10, min(200, kmh))
    }

    /// 纯几何急弯检测：连续约 45m 窗口内航向角突变 ≥ 58° 时标注急弯图标（icon 16），间隔 ≥ 150m 去重。
    private static func detectSharpCurves(_ route: MotorRoute) -> [Facility] {
        let pts = route.points
        let cum = route.cum
        guard pts.count >= 5, cum.count == pts.count else { return [] }
        var out: [Facility] = []
        var lastAlong = -200.0
        var i = 1
        while i < pts.count - 1 {
            let curAlong = cum[i]
            if curAlong - lastAlong < 150 { i += 1; continue }
            // 向后找 ~25m、向前找 ~25m
            var prev = i - 1
            while prev > 0 && curAlong - cum[prev] < 25 { prev -= 1 }
            var next = i + 1
            while next < pts.count - 1 && cum[next] - curAlong < 25 { next += 1 }
            if curAlong - cum[prev] >= 15 && cum[next] - curAlong >= 15 {
                let bIn = RouteShape.bearing(pts[prev], pts[i])
                let bOut = RouteShape.bearing(pts[i], pts[next])
                var delta = bOut - bIn
                while delta > 180 { delta -= 360 }
                while delta < -180 { delta += 360 }
                if abs(delta) >= 58 && abs(delta) <= 165 {
                    out.append(Facility(point: pts[i], along: curAlong, speed: 0, icon: 16))
                    lastAlong = curAlong
                }
            }
            i += 1
        }
        return out
    }
}
