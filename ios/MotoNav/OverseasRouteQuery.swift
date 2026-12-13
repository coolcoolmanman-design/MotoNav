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

    /// 唯一入口：按当前国外源分流。坐标系始终是 WGS-84，海外 MapGeo.wgsToGcj 直通，不做转换。
    /// Apple 在有 Google Key 时支持失败回退：部分地区的 Apple 账号/网络会返回「路线不可用」，
    /// 此时不把用户卡死，直接用 Google 算同一条路线（底图仍按当前源走）。
    static func load(_ request: MotorRequest, provider: OverseasProvider) async throws -> [MotorRoute] {
        switch provider {
        case .apple:
            do { return try await loadApple(request) }
            catch {
                if Task.isCancelled { throw error }
                guard !Settings.shared.googleKeyInUse.isEmpty else {
                    throw Fail("Apple 地图算路不可用（\(error.localizedDescription)）。可切到 Google 源，或在 Key 设置填写 Google Key 后自动回退。")
                }
                do { return try await loadGoogle(request) }
                catch let googleError {
                    throw Fail("Apple 算路不可用（\(error.localizedDescription)）；Google 回退也失败（\(googleError.localizedDescription)）")
                }
            }
        case .google:
            return try await loadGoogle(request)
        }
    }

    // MARK: - Apple MKDirections

    private static func loadApple(_ request: MotorRequest) async throws -> [MotorRoute] {
        guard !request.bicycle else { throw Fail("国外导航暂不支持非机动车，请选机动车") }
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
            return buildRoute(request: request, points: pts,
                              seconds: Int(route.expectedTravelTime.rounded()),
                              meters: Int(route.distance.rounded()),
                              turnPoints: appleTurnIndices(route))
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
        if #available(iOS 16.0, *), Settings.shared.avoidHighway {
            req.highwayPreference = .avoid
        }
        // MKDirections.Request 不支持途经点（Apple 能力限制）：Apple 源忽略 vias，Google 源支持。
        return req
    }

    /// Apple 只给本地化 instructions 字符串，不可靠；转向点从 steps 的位置在 polyline 上取最近索引。
    private static func appleTurnIndices(_ route: MKRoute) -> [Int] {
        // MKRoute.steps 的 polyline 是各自分段，用其终点在整条路线上的近似位置做转向点。
        var idx: [Int] = []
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
            if best > 0 { idx.append(best); searchFrom = best }
        }
        return idx
    }

    // MARK: - Google Routes API v2 (computeRoutes)

    private static let ua = "MotoNav/0.16.2 (iOS)"
    private static let routesURL = "https://routes.googleapis.com/directions/v2:computeRoutes"
    /// 只取需要的字段：时长、距离、概览折线、每步终点（用于几何转向点）。
    private static let fieldMask = "routes.duration,routes.distanceMeters,routes.polyline.encodedPolyline,routes.legs.steps.endLocation"

    private static func loadGoogle(_ request: MotorRequest) async throws -> [MotorRoute] {
        guard !request.bicycle else { throw Fail("国外导航暂不支持非机动车，请选机动车") }
        let key = Settings.shared.googleKeyInUse
        guard !key.isEmpty else { throw Fail("请先填写 Google Maps API Key（设置 → Key 设置）") }
        guard let url = URL(string: routesURL) else { throw Fail("Google Routes 地址无效") }

        func wp(_ p: MotorPoint) -> [String: Any] {
            ["location": ["latLng": ["latitude": p.lat, "longitude": p.lng]]]
        }
        var body: [String: Any] = [
            "origin": wp(request.start),
            "destination": wp(request.end),
            "travelMode": "DRIVE",
            "computeAlternativeRoutes": true,
            "languageCode": "zh-CN",
            "units": "METRIC",
        ]
        if !request.vias.isEmpty { body["intermediates"] = request.vias.map(wp) }
        if Settings.shared.avoidHighway { body["routeModifiers"] = ["avoidHighways": true] }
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
        return routes.prefix(5).compactMap { parseGoogleRoute($0, request: request) }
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

    private static func parseGoogleRoute(_ route: [String: Any], request: MotorRequest) -> MotorRoute? {
        guard let poly = (route["polyline"] as? [String: Any])?["encodedPolyline"] as? String else { return nil }
        let pts = decodePolyline(poly).map { MotorPoint(lat: $0.latitude, lng: $0.longitude) }
        guard pts.count >= 2 else { return nil }
        let seconds = parseRoutesDuration(route["duration"] as? String)
        let meters = Int((route["distanceMeters"] as? NSNumber)?.doubleValue ?? 0)
        var turnPoints: [Int] = []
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
                    if best > 0 { turnPoints.append(best); searchFrom = best }
                }
            }
        }
        return buildRoute(request: request, points: pts, seconds: seconds, meters: meters, turnPoints: turnPoints)
    }

    /// Routes API 的 duration 是 protobuf 时长字符串（如 "165s"、"0.500s"）。
    private static func parseRoutesDuration(_ s: String?) -> Int {
        guard let s = s, let idx = s.firstIndex(of: "s") else { return 0 }
        return Int(Double(s[s.startIndex..<idx]) ?? 0)
    }

    // MARK: - 统一收敛

    private static func buildRoute(request: MotorRequest, points: [MotorPoint], seconds: Int, meters: Int, turnPoints: [Int]) -> MotorRoute {
        let total = RouteShape(points: points).cum.last ?? 0
        let n = points.count
        var stepEnds = turnPoints.filter { $0 > 0 && $0 < n }
        if stepEnds.isEmpty || stepEnds.last != n - 1 { stepEnds.append(n - 1) }
        var steps: [MotorStep] = []
        var prev = 0
        for end in stepEnds {
            let dir = geometryDir(points, from: prev, to: end)
            steps.append(MotorStep(instruction: dir, road: "", action: dir, end: end, start: prev,
                                   distance: Int(RouteShape(points: points).cum[end] - RouteShape(points: points).cum[prev])))
            prev = end
        }
        let secs = seconds > 0 ? seconds : Int(total / 12.0)
        return MotorRoute(request: request, points: points, steps: steps, seconds: secs)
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
