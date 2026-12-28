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

    /// 0.16.2.220（审核 H1）：统一语义。provider 的每个 step 描述「在该 step 起点
    /// 做什么动作、然后沿哪条路走完这一段」。TurnStop 原样保存 provider step：
    /// index = 本段终点在 polyline 上的索引，road = 本段行驶的路名，
    /// dirOverride/maneuverHint = 本段**起点**的转向动作。
    /// buildRoute 负责错位一格：当前段显示的转向 = 下一个 step 的起点动作，
    /// 指令路名 = 下一个 step 的路名（转弯后进入的路）；最后一段强制到达。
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
        // 0.16.2.220（审核 H3）：MKDirections 不支持途经点。旧版静默忽略 vias，
        // 路线根本不经过途经点且界面无提示；改为逐段算路再拼接（每段取第一条），
        // 任一段失败整体报错，绝不悄悄丢途经点。
        if !request.vias.isEmpty {
            return [try await loadAppleViaSegments(request)]
        }
        do {
            let routes = try await calculateApple(request)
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
        } catch is CancellationError {
            // 0.16.2.220（审核 H4）：取消就是取消，不许吞掉再去跑 20s OSRM 兜底。
            throw CancellationError()
        } catch {
            // 0.16.2.198：在国内网络/定位下 Apple MapKit 走高德后端，海外 MKDirections 会固定报「路线不可用」；
            // 自动走免 Key 的 OSRM 全球路网兜底（WGS-84，含完整路名与多路线），身处海外时仍优先原生 Apple。
            if Task.isCancelled { throw CancellationError() }
            if let osrmRoutes = try? await loadOsrmFallback(request), !osrmRoutes.isEmpty {
                return osrmRoutes
            }
            throw error
        }
    }

    /// 0.16.2.220（审核 H4）：MKDirections 可取消封装。旧版 continuation 不响应
    /// Task 取消，偏航重算 watchdog 宣布超时后请求还在跑、旧结果还会回来。
    /// 用 withTaskCancellationHandler 真正 cancel 掉 MKDirections；
    /// continuation 只 resume 一次（cancel 与回调竞态靠锁内 once 标志）。
    private static func calculateApple(_ request: MotorRequest) async throws -> [MKRoute] {
        final class Box {
            var directions: MKDirections?
            var resumed = false
            let lock = NSLock()
            func claimResume() -> Bool {
                lock.lock(); defer { lock.unlock() }
                if resumed { return false }
                resumed = true; return true
            }
            func cancel() {
                lock.lock(); let d = directions; lock.unlock()
                d?.cancel()
            }
        }
        let box = Box()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<[MKRoute], Error>) in
                DispatchQueue.main.async {
                    if Task.isCancelled {
                        if box.claimResume() { c.resume(throwing: CancellationError()) }
                        return
                    }
                    let directions = MKDirections(request: mkRequest(request))
                    box.lock.lock(); box.directions = directions; box.lock.unlock()
                    directions.calculate { response, error in
                        guard box.claimResume() else { return }
                        if Task.isCancelled { c.resume(throwing: CancellationError()); return }
                        if let error = error { c.resume(throwing: error); return }
                        let rs = response?.routes ?? []
                        guard !rs.isEmpty else { c.resume(throwing: Fail("Apple 地图未找到路线")); return }
                        c.resume(returning: Array(rs.prefix(5)))
                    }
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    /// 0.16.2.220（审核 H3）：Apple 源带途经点时逐段 MKDirections 拼接。
    /// 每段取第一条路线；polyline 首尾去重衔接，turnStops 索引按拼接偏移平移，
    /// 段与段之间的衔接点补一个「途经点」step（动作由下一段首 step 决定）。
    private static func loadAppleViaSegments(_ request: MotorRequest) async throws -> MotorRoute {
        var waypoints: [MotorPoint] = [request.start]
        waypoints.append(contentsOf: request.vias)
        waypoints.append(request.end)
        var allPts: [MotorPoint] = []
        var allStops: [TurnStop] = []
        var totalSeconds = 0
        var totalMeters = 0
        var notices: [String] = []
        var tolls = false
        for i in 0..<(waypoints.count - 1) {
            try Task.checkCancellation()
            let segRequest = MotorRequest(start: waypoints[i], end: waypoints[i + 1])
            let routes: [MKRoute]
            do {
                routes = try await calculateApple(segRequest)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // 分段失败同样尝试 OSRM（OSRM 原生支持途经点，一次算完整条）
                if let osrm = try? await loadOsrmFallback(request), let first = osrm.first {
                    return first
                }
                throw Fail("Apple 地图第 \(i + 1) 段路线规划失败：\(error.localizedDescription)")
            }
            guard let route = routes.first else { throw Fail("Apple 地图未找到路线") }
            let pts = polylineCoords(route.polyline).map { MotorPoint(lat: $0.latitude, lng: $0.longitude) }
            guard pts.count >= 2 else { throw Fail("Apple 地图路线数据不完整") }
            let offset = allPts.isEmpty ? 0 : allPts.count - 1
            if allPts.isEmpty { allPts = pts } else { allPts.append(contentsOf: pts.dropFirst()) }
            for stop in appleTurnStops(route) {
                allStops.append(TurnStop(index: stop.index + offset, road: stop.road,
                                         dirOverride: stop.dirOverride, maneuverHint: stop.maneuverHint,
                                         stepDistM: stop.stepDistM, stepDurS: stop.stepDurS))
            }
            totalSeconds += Int(route.expectedTravelTime.rounded())
            totalMeters += Int(route.distance.rounded())
            for n in route.advisoryNotices where !notices.contains(n) { notices.append(n) }
            if #available(iOS 16.0, *), route.hasTolls { tolls = true }
        }
        return buildRoute(request: request, points: allPts, seconds: totalSeconds,
                          meters: totalMeters, turnStops: allStops,
                          advisories: notices, hasTolls: tolls)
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
            // 0.16.2.220（审核 H1/M9）：OSRM step 的 maneuver 在段起点、name 是本段路名，
            // 与 Google/Apple 统一语义交给 buildRoute 错位。段终点 = 下一个 step 的
            // maneuver 位置（最后一个 step 到终点）。匹配用单调游标 + 局部窗口，
            // 不再每 step 全表扫描（长路线 O(步数×点数) 冻 UI）。
            var rawSteps: [(lat: Double, lng: Double, road: String, dir: String?, hint: String, dist: Int, dur: Int)] = []
            if let legs = r["legs"] as? [[String: Any]] {
                for leg in legs {
                    guard let steps = leg["steps"] as? [[String: Any]] else { continue }
                    for step in steps {
                        let name = (step["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let ref = (step["ref"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let road = !name.isEmpty ? name : ref
                        guard let maneuver = step["maneuver"] as? [String: Any],
                              let loc = maneuver["location"] as? [Double], loc.count >= 2 else { continue }
                        let (dirOv, hint) = mapOsrmManeuver(type: maneuver["type"] as? String ?? "",
                                                            modifier: maneuver["modifier"] as? String ?? "")
                        rawSteps.append((lat: loc[1], lng: loc[0], road: road, dir: dirOv, hint: hint,
                                         dist: Int(((step["distance"] as? NSNumber)?.doubleValue ?? 0).rounded()),
                                         dur: Int(((step["duration"] as? NSNumber)?.doubleValue ?? 0).rounded())))
                    }
                }
            }
            var stops: [TurnStop] = []
            var cursor = 0
            for (i, raw) in rawSteps.enumerated() {
                let endIndex: Int
                if i + 1 < rawSteps.count {
                    endIndex = nearestIndex(in: pts, lat: rawSteps[i + 1].lat, lng: rawSteps[i + 1].lng, from: cursor)
                } else {
                    endIndex = pts.count - 1
                }
                guard endIndex > cursor || stops.isEmpty else { continue }
                stops.append(TurnStop(index: max(endIndex, min(cursor + 1, pts.count - 1)), road: raw.road,
                                      dirOverride: raw.dir, maneuverHint: raw.hint,
                                      stepDistM: raw.dist, stepDurS: raw.dur))
                cursor = max(cursor, endIndex)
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
        // MKDirections.Request 不支持途经点：loadApple 对带 vias 的请求逐段拼接（H3），到这里的请求一定无 vias。
        return req
    }

    /// Apple 转向点从 steps 的位置在 polyline 上单调向前取最近索引，同时提取路名供圆屏 HUD 正向展示。
    private static func appleTurnStops(_ route: MKRoute) -> [TurnStop] {
        var stops: [TurnStop] = []
        let all = polylineCoords(route.polyline)
        guard all.count > 1 else { return [] }
        var searchFrom = 0
        let allPts = all.map { MotorPoint(lat: $0.latitude, lng: $0.longitude) }
        for step in route.steps {
            // MKRoute.Step.polyline 是 MKPolyline：单调向前匹配，避免立交桥/折返路线配错分支。
            // 0.16.2.220（M9）：窗口化匹配，不再每 step 扫到表尾。
            let poly = step.polyline
            guard poly.pointCount > 0 else { continue }
            let end = poly.points()[poly.pointCount - 1].coordinate
            let best = nearestIndex(in: allPts, lat: end.latitude, lng: end.longitude, from: searchFrom)
            if best > 0 {
                // Apple step.instructions 描述段起点动作 + 本段路名；动作交给几何
                // （buildRoute 错位后用段末几何算向），路名即本段路名。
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
        // 0.16.2.220（审核 H4）：取消不许被 try? 吞掉再跑一轮 DRIVE（串行最坏 50s 的来源之一）。
        if Settings.shared.overseasTwoWheeler {
            do {
                let twoWheeler = try await requestGoogle(request, key: key, travelMode: "TWO_WHEELER")
                if !twoWheeler.isEmpty { return twoWheeler }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                // TWO_WHEELER 不支持的地区会 400：落到 DRIVE（原行为保留）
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
            // 0.16.2.220（审核 L8）：alternatives 与 intermediates 同时传部分地区 400，
            // 带途经点时关备选路线；指令语言跟随系统（海外路牌多为当地语言/英文，
            // 写死 zh-CN 时指令全中文与路牌对不上），无系统语言时回退 en。
            "computeAlternativeRoutes": request.vias.isEmpty,
            "languageCode": Locale.preferredLanguages.first ?? "en",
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
        req.timeoutInterval = 20   // 0.16.2.220（H4）：与重算 watchdog 的 provider 超时对齐（见 MotorReroutePolicy）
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
                    // 0.16.2.220（M9）：单调游标 + 局部窗口匹配，不再全表扫描。
                    let best = nearestIndex(in: pts, lat: endLat, lng: endLng, from: searchFrom)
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

    /// 0.16.2.220（审核 H1）：把 provider steps 收敛成 MotorStep，语义统一为
    /// 「当前段末尾的转向动作 + 转弯后进入的路名」：
    /// - step.road = 本段正在行驶的路名（segmentRoads / 当前路名展示用）；
    /// - step.action / instruction = 段末转向（取下一个 provider step 的起点动作）
    ///   + 下一段路名；没有原生动作时用段末几何算向；
    /// - 最后一段强制「到达目的地」，不再几何乱报左/右/掉头。
    private static func buildRoute(request: MotorRequest, points: [MotorPoint], seconds: Int, meters: Int,
                                   turnStops: [TurnStop], routeName: String = "", advisories: [String] = [],
                                   hasTolls: Bool = false, trafficSegments: [MotorTrafficSeg] = []) -> MotorRoute {
        let shape = RouteShape(points: points)
        let total = shape.cum.last ?? 0
        let n = points.count
        // 规范化：索引单调递增、落在 (0, n)，同终点只留第一个
        var stops: [TurnStop] = []
        for stop in turnStops {
            let idx = min(max(stop.index, 1), n - 1)
            if let last = stops.last, idx <= last.index { continue }
            stops.append(TurnStop(index: idx, road: stop.road, dirOverride: stop.dirOverride,
                                  maneuverHint: stop.maneuverHint,
                                  stepDistM: stop.stepDistM, stepDurS: stop.stepDurS))
        }
        if stops.isEmpty || stops.last?.index != n - 1 {
            // provider 没覆盖到终点：补尾段，路名沿用最后一段
            stops.append(TurnStop(index: n - 1, road: stops.last?.road ?? ""))
        }
        var steps: [MotorStep] = []
        var prev = 0
        for (i, stop) in stops.enumerated() {
            let end = stop.index
            guard end > prev else { continue }
            let isLast = (i == stops.count - 1) || end == n - 1
            let next: TurnStop? = isLast ? nil : stops[i + 1]
            let dir: String
            let actionCn: String
            let instr: String
            if isLast {
                dir = "S"
                actionCn = "到达目的地"
                instr = "到达目的地"
            } else {
                // 段末转向 = 下一个 provider step 的起点动作；无原生动作时几何算向
                dir = next?.dirOverride ?? geometryDir(points, shape: shape, at: end)
                if let hint = next?.maneuverHint, !hint.isEmpty {
                    actionCn = hint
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
                let nextRoad = next?.road ?? ""
                if nextRoad.isEmpty {
                    instr = actionCn
                } else if dir == "S" {
                    instr = "沿 \(nextRoad) 直行"
                } else {
                    instr = "\(actionCn)进入 \(nextRoad)"
                }
            }
            _ = dir
            let dist = stop.stepDistM > 0 ? stop.stepDistM : Int(shape.cum[end] - shape.cum[prev])
            let dur = stop.stepDurS > 0 ? stop.stepDurS : (total > 1 ? max(1, Int((Double(seconds) * Double(dist) / total).rounded())) : 0)
            steps.append(MotorStep(instruction: instr, road: stop.road, action: actionCn, end: end, start: prev,
                                   distance: dist, duration: dur))
            prev = end
            if isLast { break }
        }
        if steps.isEmpty && n >= 2 {
            steps.append(MotorStep(instruction: "到达目的地", road: "", action: "到达目的地", end: n - 1, start: 0, distance: Int(total)))
        }
        let secs = seconds > 0 ? seconds : Int(total / 12.0)
        return MotorRoute(request: request, points: points, steps: steps, seconds: secs,
                          routeName: routeName, advisories: advisories, hasTolls: hasTolls, trafficSegments: trafficSegments)
    }

    /// 0.16.2.220（审核 M9）：单调游标窗口最近点匹配。provider step 终点沿
    /// polyline 单调前进：从游标起向前扫，距离开始持续变大（越过最近点且
    /// 远离超过阈值）就停；长直线段最多扫 4000 点后用步长抽样兜底，
    /// 避免 O(步数×点数) 在主线程冻 UI。
    private static func nearestIndex(in pts: [MotorPoint], lat: Double, lng: Double, from: Int) -> Int {
        guard !pts.isEmpty else { return 0 }
        var best = min(max(from, 0), pts.count - 1)
        var bestD = Double.greatestFiniteMagnitude
        var i = best
        var scanned = 0
        while i < pts.count {
            let p = pts[i]
            let d = (p.lat - lat) * (p.lat - lat) + (p.lng - lng) * (p.lng - lng)
            if d < bestD { bestD = d; best = i }
            // 已越过最近点且距离明显回升（约 >150m 量级）→ 后面只会更远
            if i > best && d > bestD + 2.0e-6 && scanned > 8 { break }
            scanned += 1
            if scanned > 4000 {
                // 超长段：抽样跳扫到表尾附近再细扫尾部
                let jump = max(1, (pts.count - i) / 200)
                if jump > 1 { i += jump; continue }
            }
            i += 1
        }
        return best
    }

    /// 0.16.2.220（审核 H1）：OSRM maneuver（type + modifier，描述段起点动作）
    /// → 圆屏方向代码与中文动作词，与 Google maneuver 同一套编码。
    private static func mapOsrmManeuver(type: String, modifier: String) -> (dir: String?, hint: String) {
        switch type {
        case "depart", "arrive", "continue", "merge", "new name", "notification":
            return ("S", "直行")
        case "roundabout", "rotary", "roundabout turn", "exit roundabout", "exit rotary":
            switch modifier {
            case "left", "sharp left": return ("L", "环岛左转")
            case "right", "sharp right": return ("R", "环岛右转")
            default: return (nil, "环岛直行")
            }
        default:
            break
        }
        switch modifier {
        case "left", "sharp left": return ("L", "左转")
        case "slight left": return ("SL", "向左前方")
        case "right", "sharp right": return ("R", "右转")
        case "slight right": return ("SR", "向右前方")
        case "uturn": return ("U", "掉头")
        case "straight": return ("S", "直行")
        default: return (nil, "")
        }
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
        // 0.16.2.220（审核 L7）：单字标记「上/沿」会把「上环路」截成「环路」，
        // 只保留多字标记 + 「上/沿」后跟空格或路名起始的组合；
        // 且优先取最靠后的标记位置（「沿 X 行驶，进入 Y」应取 Y）。
        let markers = [
            "进入", "驶入", "并入", "沿着", "前往", "上 ", "沿 ",
            " onto ", " on ", " toward ", " towards ", " via ", " into "
        ]
        let lower = s.lowercased()
        var bestTail: String?
        var bestPos = -1
        for m in markers {
            if let r = lower.range(of: m) {
                let pos = lower.distance(from: lower.startIndex, to: r.lowerBound)
                let tailStart = s.index(s.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: r.upperBound))
                let tail = String(s[tailStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty && pos > bestPos {
                    bestPos = pos
                    bestTail = tail
                }
            }
        }
        if let bestTail { s = bestTail }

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

    /// 几何算向（0.16.2.220 审核 H1 重写）：转向点在段末 `at` 处，
    /// bearingIn 取段末前约 25m → 转向点，bearingOut 取转向点 → 其后约 25m。
    /// 旧版 bearingIn 取段首之前方向：先左转、直行、再右转的路段会被算成直行；
    /// 最后一点 bearingOut = atan2(0,0) 还会乱报方向（终点段已由 buildRoute 强制到达）。
    private static func geometryDir(_ points: [MotorPoint], shape: RouteShape, at: Int) -> String {
        guard points.count > 2, at > 0, at < points.count - 1 else { return "S" }
        let cum = shape.cum
        guard cum.count == points.count else { return "S" }
        func indexAtAlong(_ target: Double) -> Int {
            var lo = 0, hi = cum.count - 1
            while lo < hi {
                let mid = (lo + hi) / 2
                if cum[mid] < target { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }
        let turnAlong = cum[at]
        let inIdx = indexAtAlong(max(0, turnAlong - 25))
        let outIdx = indexAtAlong(min(cum[cum.count - 1], turnAlong + 25))
        guard inIdx < at, outIdx > at else { return "S" }
        let bearingIn = RouteShape.bearing(points[inIdx], points[at])
        let bearingOut = RouteShape.bearing(points[at], points[outIdx])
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
            // 0.16.2.220（审核 L7）：校验经纬度范围，坏数据直接截断不进路线
            guard lat.isFinite, lng.isFinite, abs(lat) <= 90, abs(lng) <= 180 else { break }
            coords.append(CLLocationCoordinate2D(latitude: lat, longitude: lng))
        }
        return coords
    }
}
