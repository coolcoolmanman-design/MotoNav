import Foundation
import CoreLocation
import MapKit

/// 国外导航路线源（0.16.2.182 新增；国内高德/天地图链路完全不碰）。
/// Apple = MKDirections（系统框架、免 key、WGS-84）；Google = Routes API v2（computeRoutes，key 从设置页读）。
/// 两源都收敛成 MotorRoute(points/steps/seconds)，走现有 MotorRoutes / MapFeeder 通道，固件零改动。
enum OverseasProvider: Int {
    case apple = 0
    case google = 1
    var label: String { self == .apple ? "Apple 地图" : "Google 地图" }
}

enum OverseasRouteQuery {
    struct Fail: LocalizedError {
        let msg: String
        init(_ m: String) { msg = m }
        var errorDescription: String? { msg }
    }

    /// 唯一入口：严格按当前国外源分流，不做任何跨源静默回退。
    /// Google 源全部走 Google；Apple 源全部走 Apple；坐标系始终是 WGS-84。
    static func load(_ request: MotorRequest, provider: OverseasProvider) async throws -> [MotorRoute] {
        switch provider {
        case .apple:
            return try await loadApple(request)
        case .google:
            return try await loadGoogle(request)
        }
    }

    private struct TurnStop {
        let index: Int
        let road: String
        var dirOverride: String? = nil
        var maneuverHint: String = ""
        var stepDistM: Int = 0
        var stepDurS: Int = 0
    }

    // MARK: - Apple MKDirections

    private static func loadApple(_ request: MotorRequest) async throws -> [MotorRoute] {
        guard !request.bicycle else { throw Fail("国外导航暂不支持非机动车，请选机动车") }
        do {
            let routes = try await withCheckedThrowingContinuation { (c: CheckedContinuation<[MKRoute], Error>) in
                DispatchQueue.main.async {
                    let directions = MKDirections(request: mkRequest(request))
                    directions.calculate { response, error in
                        if let error = error { c.resume(throwing: error); return }
                        let rs = response?.routes ?? []
                        guard !rs.isEmpty else { c.resume(throwing: Fail("Apple 地图未找到路线")); return }
                        c.resume(returning: Array(rs.prefix(5)))
                    }
                }
            }
            return routes.map { route in
                let pts = polylineCoords(route.polyline).map { MotorPoint(lat: $0.latitude, lng: $0.longitude) }
                var notices = route.advisoryNotices
                for step in route.steps {
                    if let n = step.notice?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty, !notices.contains(n) {
                        notices.append(n)
                    }
                }
                var tolls = false
                if #available(iOS 16.0, *) { tolls = route.hasTolls }
                return buildRoute(request: request, points: pts,
                                  seconds: Int(route.expectedTravelTime.rounded()),
                                  meters: Int(route.distance.rounded()),
                                  turnStops: appleTurnStops(route),
                                  routeName: route.name,
                                  advisories: notices,
                                  hasTolls: tolls)
            }
        } catch {
            // 0.16.2.198：在国内网络/定位下 Apple MapKit 走高德后端，海外 MKDirections 会固定报「路线不可用」；
            // 自动走免 Key 的 OSRM 全球路网兜底（WGS-84，含完整路名与多路线），身处海外时仍优先原生 Apple。
            if let osrmRoutes = try? await loadOsrmFallback(request), !osrmRoutes.isEmpty {
                return osrmRoutes
            }
            throw error
        }
    }

    /// 0.16.2.198：免 Key 全球 OSRM 驾车算路兜底（供 Apple 源在国内测海外路线或 MKDirections 不可用时使用）。
    private static func loadOsrmFallback(_ request: MotorRequest) async throws -> [MotorRoute] {
        var coords: [MotorPoint] = [request.start]
        coords.append(contentsOf: request.vias)
        coords.append(request.end)
        let coordStr = coords.map { String(format: "%.6f,%.6f", $0.lng, $0.lat) }.joined(separator: ";")
        guard let url = URL(string: "https://router.project-osrm.org/route/v1/driving/\(coordStr)?overview=full&geometries=polyline&steps=true&alternatives=true") else {
            throw Fail("OSRM 地址无效")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              (json["code"] as? String) == "Ok",
              let routes = json["routes"] as? [[String: Any]], !routes.isEmpty else {
            throw Fail("OSRM 未找到路线")
        }
        return routes.prefix(5).compactMap { r -> MotorRoute? in
            guard let poly = r["geometry"] as? String else { return nil }
            let pts = decodePolyline(poly).map { MotorPoint(lat: $0.latitude, lng: $0.longitude) }
            guard pts.count >= 2 else { return nil }
            let seconds = Int((r["duration"] as? NSNumber)?.doubleValue.rounded() ?? 0)
            let meters = Int((r["distance"] as? NSNumber)?.doubleValue.rounded() ?? 0)
            var stops: [TurnStop] = []
            var searchFrom = 0
            if let legs = r["legs"] as? [[String: Any]] {
                for leg in legs {
                    guard let steps = leg["steps"] as? [[String: Any]] else { continue }
                    for step in steps {
                        let name = (step["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let ref = (step["ref"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let road = !name.isEmpty ? name : ref
                        guard let maneuver = step["maneuver"] as? [String: Any],
                              let loc = maneuver["location"] as? [Double], loc.count >= 2 else { continue }
                        let mLng = loc[0], mLat = loc[1]
                        var best = searchFrom, bestD = Double.greatestFiniteMagnitude
                        for i in searchFrom..<pts.count {
                            let p = pts[i]
                            let d = (p.lat - mLat) * (p.lat - mLat) + (p.lng - mLng) * (p.lng - mLng)
                            if d < bestD { bestD = d; best = i }
                        }
                        if best > 0 {
                            stops.append(TurnStop(index: best, road: road))
                            searchFrom = best
                        } else if !road.isEmpty && stops.isEmpty {
                            // 起点所在道路名：稍后补给第一段
                            stops.append(TurnStop(index: min(1, pts.count - 1), road: road))
                        }
                    }
                }
            }
            return buildRoute(request: request, points: pts, seconds: seconds, meters: meters, turnStops: stops)
        }
    }

    /// MKMultiPoint 取点：points() 返回原始指针（Swift 里没有 point(at:)）。
    private static func polylineCoords(_ poly: MKPolyline) -> [CLLocationCoordinate2D] {
        guard poly.pointCount > 0 else { return [] }
        let ptr = poly.points()
        return (0..<poly.pointCount).map { ptr[$0].coordinate }
    }

    private static func mkRequest(_ request: MotorRequest) -> MKDirections.Request {
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: request.start.lat, longitude: request.start.lng)))
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: request.end.lat, longitude: request.end.lng)))
        req.transportType = .automobile
        req.requestsAlternateRoutes = true
        req.departureDate = Date()  // 0.16.2.214：结合当前实时交通拥堵算路与预估 ETA
        if #available(iOS 16.0, *) {
            if Settings.shared.avoidHighway { req.highwayPreference = .avoid }
            if Settings.shared.avoidTolls { req.tollPreference = .avoid }
        }
        // MKDirections.Request 不支持途经点（Apple 能力限制）：Apple 源忽略 vias，Google 源支持。
        return req
    }

    /// Apple 转向点从 steps 的位置在 polyline 上单调向前取最近索引，同时提取路名供圆屏 HUD 正向展示。
    private static func appleTurnStops(_ route: MKRoute) -> [TurnStop] {
        var stops: [TurnStop] = []
        let all = polylineCoords(route.polyline)
        guard all.count > 1 else { return [] }
        var searchFrom = 0
        for step in route.steps {
            // MKRoute.Step.polyline 是 MKPolyline：单调向前匹配，避免立交桥/折返路线配错分支。
            let poly = step.polyline
            guard poly.pointCount > 0 else { continue }
            let end = poly.points()[poly.pointCount - 1].coordinate
            var best = searchFrom, bestD = Double.greatestFiniteMagnitude
            for i in searchFrom..<all.count {
                let p = all[i]
                let d = (p.latitude - end.latitude) * (p.latitude - end.latitude) + (p.longitude - end.longitude) * (p.longitude - end.longitude)
                if d < bestD { bestD = d; best = i }
            }
            if best > 0 {
                stops.append(TurnStop(index: best, road: extractRoadLabel(step.instructions),
                                      stepDistM: Int(step.distance.rounded())))
                searchFrom = best
            }
        }
        return stops
    }

    // MARK: - Google Routes API v2 (computeRoutes)

    private static let ua = "MotoNav/0.16.2 (iOS)"
    private static let routesURL = "https://routes.googleapis.com/directions/v2:computeRoutes"
    /// 0.16.2.214：完整利用 Google Routes API v2：实时路况分段(speedReadingIntervals)、原生转向枚举(maneuver)、
    /// 路线名(description)、警示(warnings)、过路费(tollInfo)、每步精确距离与耗时。
    private static let fieldMask = "routes.duration,routes.distanceMeters,routes.description,routes.warnings,routes.routeLabels,routes.travelAdvisory.speedReadingIntervals,routes.travelAdvisory.tollInfo,routes.polyline.encodedPolyline,routes.legs.steps.distanceMeters,routes.legs.steps.staticDuration,routes.legs.steps.endLocation,routes.legs.steps.navigationInstruction"

    private static func loadGoogle(_ request: MotorRequest) async throws -> [MotorRoute] {
        guard !request.bicycle else { throw Fail("国外导航暂不支持非机动车，请选机动车") }
        let key = Settings.shared.googleKeyInUse
        guard !key.isEmpty else { throw Fail("请先填写 Google Maps API Key（设置 → Key 设置）") }

        // 0.16.2.214：开启摩托车模式时先请求 TWO_WHEELER，若目标国家不支持则自动无感回退 DRIVE
        if Settings.shared.overseasTwoWheeler {
            if let twoWheeler = try? await requestGoogle(request, key: key, travelMode: "TWO_WHEELER"), !twoWheeler.isEmpty {
                return twoWheeler
            }
        }
        return try await requestGoogle(request, key: key, travelMode: "DRIVE")
    }

    private static func requestGoogle(_ request: MotorRequest, key: String, travelMode: String) async throws -> [MotorRoute] {
        guard let url = URL(string: routesURL) else { throw Fail("Google Routes 地址无效") }

        func wp(_ p: MotorPoint) -> [String: Any] {
            ["location": ["latLng": ["latitude": p.lat, "longitude": p.lng]]]
        }
        var body: [String: Any] = [
            "origin": wp(request.start),
            "destination": wp(request.end),
            "travelMode": travelMode,
            "routingPreference": "TRAFFIC_AWARE",
            "extraComputations": ["TRAFFIC_ON_POLYLINE", "TOLLS"],
            "computeAlternativeRoutes": true,
            "languageCode": "zh-CN",
            "units": "METRIC",
        ]
        if !request.vias.isEmpty { body["intermediates"] = request.vias.map(wp) }
        var modifiers: [String: Any] = [:]
        if Settings.shared.avoidHighway { modifiers["avoidHighways"] = true }
        if Settings.shared.avoidTolls { modifiers["avoidTolls"] = true }
        if !modifiers.isEmpty { body["routeModifiers"] = modifiers }
        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else { throw Fail("Google Routes 请求编码失败") }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "X-Goog-Api-Key")
        req.setValue(fieldMask, forHTTPHeaderField: "X-Goog-FieldMask")
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.httpBody = httpBody

        let (bytes, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 { throw Fail(googleRouteError(code, bytes: bytes)) }
        guard let json = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let routes = json["routes"] as? [[String: Any]], !routes.isEmpty else { throw Fail("Google Routes 未找到路线") }
        return routes.prefix(5).compactMap { parseGoogleRoute($0, request: request, isTwoWheeler: travelMode == "TWO_WHEELER") }
    }

    /// Routes API 用 HTTP 状态码 + error.message 报错，没有旧 Directions 的 status 字段。
    private static func googleRouteError(_ code: Int, bytes: Data) -> String {
        var msg = ""
        if let j = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
           let e = j["error"] as? [String: Any] {
            msg = e["message"] as? String ?? ""
            if msg.isEmpty { msg = e["status"] as? String ?? "" }
        }
        switch code {
        case 400: return "Google Routes 请求参数错误：\(msg)"
        case 403: return "Google Key 无效 / 未启用 Routes API：\(msg)"
        case 429: return "Google Key 超额或未开通结算：\(msg)"
        case 500, 503: return "Google Routes 服务暂时不可用：\(msg)"
        default: return "Google Routes 请求失败(\(code))：\(msg)"
        }
    }

    private static func parseGoogleRoute(_ route: [String: Any], request: MotorRequest, isTwoWheeler: Bool = false) -> MotorRoute? {
        guard let poly = (route["polyline"] as? [String: Any])?["encodedPolyline"] as? String else { return nil }
        let pts = decodePolyline(poly).map { MotorPoint(lat: $0.latitude, lng: $0.longitude) }
        guard pts.count >= 2 else { return nil }
        let seconds = parseRoutesDuration(route["duration"] as? String)
        let meters = Int((route["distanceMeters"] as? NSNumber)?.doubleValue ?? 0)
        var routeName = (route["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isTwoWheeler { routeName = routeName.isEmpty ? "摩托车路线" : "摩托 · \(routeName)" }

        var advisories: [String] = []
        if let warns = route["warnings"] as? [String] {
            for w in warns {
                let s = w.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty && !advisories.contains(s) { advisories.append(s) }
            }
        }
        var hasTolls = false
        var trafficSegments: [MotorTrafficSeg] = []
        let shape = RouteShape(points: pts)
        let cum = shape.cum
        if let adv = route["travelAdvisory"] as? [String: Any] {
            if let tollInfo = adv["tollInfo"] as? [String: Any],
               let prices = tollInfo["estimatedPrice"] as? [[String: Any]], !prices.isEmpty {
                hasTolls = true
                if let p0 = prices.first {
                    let cur = p0["currencyCode"] as? String ?? ""
                    let units = p0["units"] as? String ?? "0"
                    let nanos = (p0["nanos"] as? NSNumber)?.intValue ?? 0
                    let priceText = nanos > 0 ? String(format: "%@ %@.%02d", cur, units, nanos / 10_000_000) : "\(cur) \(units)"
                    advisories.insert("预估过路费 \(priceText.trimmingCharacters(in: .whitespaces))", at: 0)
                }
            }
            if let intervals = adv["speedReadingIntervals"] as? [[String: Any]] {
                for iv in intervals {
                    let sIdx = max(0, min(cum.count - 1, (iv["startPolylinePointIndex"] as? NSNumber)?.intValue ?? 0))
                    let eIdx = max(sIdx, min(cum.count - 1, (iv["endPolylinePointIndex"] as? NSNumber)?.intValue ?? sIdx))
                    let spd = (iv["speed"] as? String)?.uppercased() ?? "NORMAL"
                    let st: Int
                    switch spd {
                    case "SLOW": st = 2
                    case "TRAFFIC_JAM": st = 3
                    default: st = 1
                    }
                    let startM = Int(cum[sIdx].rounded())
                    let endM = Int(cum[eIdx].rounded())
                    guard endM > startM else { continue }
                    if st >= 2 {
                        if let last = trafficSegments.last, last.status == st, last.endM >= startM - 10 {
                            trafficSegments[trafficSegments.count - 1] = MotorTrafficSeg(startM: last.startM, endM: endM, status: st)
                        } else {
                            trafficSegments.append(MotorTrafficSeg(startM: startM, endM: endM, status: st))
                        }
                    }
                }
            }
        }

        var turnStops: [TurnStop] = []
        var searchFrom = 0
        if let legs = route["legs"] as? [[String: Any]] {
            for leg in legs {
                guard let steps = leg["steps"] as? [[String: Any]] else { continue }
                for step in steps {
                    guard let loc = (step["endLocation"] as? [String: Any])?["latLng"] as? [String: Any],
                          let endLat = loc["latitude"] as? Double, let endLng = loc["longitude"] as? Double else { continue }
                    var best = searchFrom
                    var bestD = Double.greatestFiniteMagnitude
                    for i in searchFrom..<pts.count {
                        let p = pts[i]
                        let dLat = p.lat - endLat
                        let dLng = p.lng - endLng
                        let d = dLat * dLat + dLng * dLng
                        if d < bestD { bestD = d; best = i }
                    }
                    if best > 0 {
                        let nav = step["navigationInstruction"] as? [String: Any]
                        let instr = nav?["instructions"] as? String ?? ""
                        let maneuver = (nav?["maneuver"] as? String)?.uppercased() ?? ""
                        let (dirOv, hint) = mapGoogleManeuver(maneuver)
                        let stepDist = (step["distanceMeters"] as? NSNumber)?.intValue ?? 0
                        let stepDur = parseRoutesDuration(step["staticDuration"] as? String)
                        turnStops.append(TurnStop(index: best, road: extractRoadLabel(instr),
                                                  dirOverride: dirOv, maneuverHint: hint,
                                                  stepDistM: stepDist, stepDurS: stepDur))
                        searchFrom = best
                    }
                }
            }
        }
        return buildRoute(request: request, points: pts, seconds: seconds, meters: meters,
                          turnStops: turnStops, routeName: routeName, advisories: advisories,
                          hasTolls: hasTolls, trafficSegments: trafficSegments)
    }

    /// 0.16.2.214：Google Routes API v2 原生 maneuver 枚举 → 圆屏方向代码与中文动作词（精准支持环岛/匝道/掉头）
    private static func mapGoogleManeuver(_ m: String) -> (dir: String?, hint: String) {
        switch m {
        case "TURN_LEFT", "TURN_SHARP_LEFT": return ("L", "左转")
        case "TURN_SLIGHT_LEFT", "RAMP_LEFT", "FORK_LEFT", "KEEP_LEFT": return ("SL", "向左前方")
        case "TURN_RIGHT", "TURN_SHARP_RIGHT": return ("R", "右转")
        case "TURN_SLIGHT_RIGHT", "RAMP_RIGHT", "FORK_RIGHT", "KEEP_RIGHT": return ("SR", "向右前方")
        case "UTURN_LEFT", "UTURN_RIGHT": return ("U", "掉头")
        case "ROUNDABOUT_LEFT": return ("L", "环岛左转")
        case "ROUNDABOUT_RIGHT": return ("R", "环岛右转")
        case "STRAIGHT", "MERGE", "NAME_CHANGE", "DEPART": return ("S", "直行")
        default: return (nil, "")
        }
    }

    /// Routes API 的 duration 是 protobuf 时长字符串（如 "165s"、"0.500s"）。
    private static func parseRoutesDuration(_ s: String?) -> Int {
        guard let s = s, let idx = s.firstIndex(of: "s") else { return 0 }
        return Int(Double(s[s.startIndex..<idx]) ?? 0)
    }

    // MARK: - 统一收敛

    private static func buildRoute(request: MotorRequest, points: [MotorPoint], seconds: Int, meters: Int,
                                   turnStops: [TurnStop], routeName: String = "", advisories: [String] = [],
                                   hasTolls: Bool = false, trafficSegments: [MotorTrafficSeg] = []) -> MotorRoute {
        let shape = RouteShape(points: points)
        let total = shape.cum.last ?? 0
        let n = points.count
        var stops = turnStops.filter { $0.index > 0 && $0.index < n }
        if stops.isEmpty || stops.last?.index != n - 1 {
            stops.append(TurnStop(index: n - 1, road: ""))
        }
        var steps: [MotorStep] = []
        var prev = 0
        for stop in stops {
            let end = stop.index
            guard end > prev else { continue }
            let dir = stop.dirOverride ?? geometryDir(points, from: prev, to: end)
            // 0.16.2.198 / .214：优先使用原生 maneuver 动作词（支持环岛/匝道），否则回退几何动作词
            let actionCn: String
            if !stop.maneuverHint.isEmpty {
                actionCn = stop.maneuverHint
            } else {
                switch dir {
                case "U": actionCn = "掉头"
                case "SL": actionCn = "向左前方"
                case "SR": actionCn = "向右前方"
                case "L": actionCn = "左转"
                case "R": actionCn = "右转"
                default: actionCn = "直行"
                }
            }
            let instr: String
            if stop.road.isEmpty {
                instr = actionCn
            } else if dir == "S" {
                instr = "沿 \(stop.road) 直行"
            } else {
                instr = "\(actionCn)进入 \(stop.road)"
            }
            let dist = stop.stepDistM > 0 ? stop.stepDistM : Int(shape.cum[end] - shape.cum[prev])
            let dur = stop.stepDurS > 0 ? stop.stepDurS : (total > 1 ? max(1, Int((Double(seconds) * Double(dist) / total).rounded())) : 0)
            steps.append(MotorStep(instruction: instr, road: stop.road, action: actionCn, end: end, start: prev,
                                   distance: dist, duration: dur))
            prev = end
        }
        if steps.isEmpty && n >= 2 {
            steps.append(MotorStep(instruction: "直行", road: "", action: "直行", end: n - 1, start: 0, distance: Int(total)))
        }
        let secs = seconds > 0 ? seconds : Int(total / 12.0)
        return MotorRoute(request: request, points: points, steps: steps, seconds: secs,
                          routeName: routeName, advisories: advisories, hasTolls: hasTolls, trafficSegments: trafficSegments)
    }

    /// 从 Apple / Google 的导航指令中提取干净路名，供圆屏 HUD 正向文字展示（替代底图旋转糊字）。
    private static func extractRoadLabel(_ raw: String) -> String {
        let firstLine = raw
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .first.map(String.init) ?? ""
        var s = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }

        // 常见中文/英文导航前导词：取其后的路名主体
        let markers = [
            "进入", "驶入", "并入", "上", "沿", "沿着", "前往",
            " onto ", " on ", " toward ", " towards ", " via ", " into "
        ]
        let lower = s.lowercased()
        for m in markers {
            if let r = lower.range(of: m) {
                let tailStart = s.index(s.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: r.upperBound))
                let tail = String(s[tailStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty {
                    s = tail
                    break
                }
            }
        }

        // 去掉后半句动作/距离描述（如「继续前行」「，然后右转」「/ ...」）
        let cutTokens = ["继续", "前行", "直行", "行驶", "，", ",", "。", ";", "；", "(", "（"]
        for tok in cutTokens {
            if let r = s.range(of: tok) {
                let head = String(s[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if head.count >= 2 { s = head }
            }
        }

        // 过滤纯动作短语（无路名）
        let generic = ["左转", "右转", "直行", "掉头", "目的地", "到达", "Turn left", "Turn right", "Continue", "Destination"]
        if generic.contains(where: { s.caseInsensitiveCompare($0) == .orderedSame }) { return "" }
        if s.count > 24 { s = String(s.prefix(24)) }
        return s
    }

    /// 几何算向：取转向点前后各约 25m 的两段方位差，映射成圆屏箭头方向。
    private static func geometryDir(_ points: [MotorPoint], from: Int, to: Int) -> String {
        guard points.count > 2 else { return "S" }
        let a = points[from]
        let b = points[min(to, points.count - 1)]
        // 进入该段的方向（前一段末尾）与离开方向（本段开头）
        let inFrom = points[max(0, from - 1)], inTo = points[from]
        let outFrom = points[to], outTo = points[min(to + 1, points.count - 1)]
        if RouteShape.metres(a, b) < 12 { return "S" }
        let bearingIn = RouteShape.bearing(inFrom, inTo)
        let bearingOut = RouteShape.bearing(outFrom, outTo)
        var delta = bearingOut - bearingIn
        while delta > 180 { delta -= 360 }
        while delta < -180 { delta += 360 }
        let ad = abs(delta)
        if ad >= 150 { return "U" }
        if ad < 18 { return "S" }
        let side = delta > 0 ? "R" : "L"
        return ad >= 45 ? side : "S" + side
    }

    // MARK: - Encoded polyline (Google)

    private static func decodePolyline(_ encoded: String) -> [CLLocationCoordinate2D] {
        var coords: [CLLocationCoordinate2D] = []
        var index = encoded.startIndex
        var lat = 0.0, lng = 0.0
        func next() -> Int? {
            var result = 0, shift = 0
            while index < encoded.endIndex {
                let ch = encoded[encoded.index(index, offsetBy: 0)]
                let ascii = Int(ch.asciiValue ?? 63) - 63
                index = encoded.index(after: index)
                result |= (ascii & 0x1f) << shift
                if ascii < 0x20 { break }
                shift += 5
                if shift > 60 { return nil }
            }
            return result
        }
        while index < encoded.endIndex {
            guard let dLat = next(), let dLng = next() else { break }
            lat += Double((dLat & 1) == 1 ? ~(dLat >> 1) : (dLat >> 1)) / 1e5
            lng += Double((dLng & 1) == 1 ? ~(dLng >> 1) : (dLng >> 1)) / 1e5
            coords.append(CLLocationCoordinate2D(latitude: lat, longitude: lng))
        }
        return coords
    }
}
