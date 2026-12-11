import Foundation
import CoreLocation
import MapKit

/// 国外导航路线源（0.16.2.182 新增；国内高德/天地图链路完全不碰）。
/// Apple = MKDirections（系统框架、免 key、WGS-84）；Google = Directions REST（key 从设置页读）。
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
    static func load(_ request: MotorRequest, provider: OverseasProvider) async throws -> [MotorRoute] {
        switch provider {
        case .apple: return try await loadApple(request)
        case .google: return try await loadGoogle(request)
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
        return (0..<poly.pointCount).map { MKCoordinateForMapPoint(ptr[$0]) }
    }

    private static func mkRequest(_ request: MotorRequest) -> MKDirections.Request {
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: request.start.lat, longitude: request.start.lng)))
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: request.end.lat, longitude: request.end.lng)))
        req.transportType = .automobile
        req.requestsAlternateRoutes = true
        // MKDirections.Request 不支持途经点（Apple 能力限制）：Apple 源忽略 vias，Google 源支持。
        return req
    }

    /// Apple 只给本地化 instructions 字符串，不可靠；转向点从 steps 的位置在 polyline 上取最近索引。
    private static func appleTurnIndices(_ route: MKRoute) -> [Int] {
        // MKRoute.steps 的 polyline 是各自分段，用其终点在整条路线上的近似位置做转向点。
        var idx: [Int] = []
        let all = polylineCoords(route.polyline)
        guard all.count > 1 else { return [] }
        for step in route.steps {
            // MKRoute.Step.polyline 是 MKPolyline：用 points() 指针取最后一点作该段终点。
            let poly = step.polyline
            guard poly.pointCount > 0 else { continue }
            let end = MKCoordinateForMapPoint(poly.points()[poly.pointCount - 1])
            var best = 0, bestD = Double.greatestFiniteMagnitude
            for (i, p) in all.enumerated() {
                let d = (p.latitude - end.latitude) * (p.latitude - end.latitude) + (p.longitude - end.longitude) * (p.longitude - end.longitude)
                if d < bestD { bestD = d; best = i }
            }
            if best > 0 { idx.append(best) }
        }
        return idx.sorted()
    }

    // MARK: - Google Directions REST

    private static let ua = "MotoNav/0.16.2 (iOS)"

    private static func loadGoogle(_ request: MotorRequest) async throws -> [MotorRoute] {
        guard !request.bicycle else { throw Fail("国外导航暂不支持非机动车，请选机动车") }
        let key = Settings.shared.googleKeyInUse
        guard !key.isEmpty else { throw Fail("请先填写 Google Maps API Key（设置 → Key 设置）") }
        guard var comp = URLComponents(string: "https://maps.googleapis.com/maps/api/directions/json") else { throw Fail("Google 地址无效") }
        var items = [
            URLQueryItem(name: "origin", value: "\(request.start.lat),\(request.start.lng)"),
            URLQueryItem(name: "destination", value: "\(request.end.lat),\(request.end.lng)"),
            URLQueryItem(name: "mode", value: "driving"),
            URLQueryItem(name: "key", value: key),
        ]
        if !request.vias.isEmpty {
            items.append(URLQueryItem(name: "waypoints", value: request.vias.map { "\($0.lat),\($0.lng)" }.joined(separator: "|")))
        }
        comp.queryItems = items
        guard let url = comp.url else { throw Fail("Google 请求地址无效") }
        var req = URLRequest(url: url); req.timeoutInterval = 20
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Fail("Google 路线请求失败，请检查 Key 与网络") }
        guard let json = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { throw Fail("Google 返回数据无效") }
        let status = json["status"] as? String ?? ""
        if status != "OK" { throw Fail("Google 算路失败：\(googleStatusText(status))") }
        guard let routes = json["routes"] as? [[String: Any]], !routes.isEmpty else { throw Fail("Google 未找到路线") }
        return try routes.prefix(5).map { try parseGoogleRoute($0, request: request) }
    }

    private static func googleStatusText(_ s: String) -> String {
        switch s {
        case "ZERO_RESULTS": return "无可用路线"
        case "OVER_DAILY_LIMIT", "OVER_QUERY_LIMIT": return "Key 超额或未开通结算"
        case "REQUEST_DENIED": return "Key 无效或未启用 Directions API"
        case "INVALID_REQUEST": return "请求参数错误"
        case "UNKNOWN_ERROR": return "服务暂时不可用"
        default: return s
        }
    }

    private static func parseGoogleRoute(_ route: [String: Any], request: MotorRequest) throws -> MotorRoute {
        guard let legs = route["legs"] as? [[String: Any]], let leg = legs.first else { throw Fail("Google 路线缺少路段") }
        guard let poly = (route["overview_polyline"] as? [String: Any])?["points"] as? String else { throw Fail("Google 路线缺少坐标") }
        let pts = decodePolyline(poly).map { MotorPoint(lat: $0.latitude, lng: $0.longitude) }
        guard pts.count >= 2 else { throw Fail("Google 路线坐标不足") }
        let seconds = (leg["duration"] as? [String: Any])?["value"] as? Int ?? 0
        let meters = (leg["distance"] as? [String: Any])?["value"] as? Int ?? 0
        var turnPoints: [Int] = []
        if let steps = leg["steps"] as? [[String: Any]] {
            for step in steps {
                guard let loc = step["end_location"] as? [String: Any],
                      let endLat = loc["lat"] as? Double, let endLng = loc["lng"] as? Double else { continue }
                var best = 0
                var bestD = Double.greatestFiniteMagnitude
                for (i, p) in pts.enumerated() {
                    let dLat = p.lat - endLat
                    let dLng = p.lng - endLng
                    let d = dLat * dLat + dLng * dLng
                    if d < bestD { bestD = d; best = i }
                }
                if best > 0 { turnPoints.append(best) }
            }
        }
        return buildRoute(request: request, points: pts, seconds: seconds, meters: meters, turnPoints: turnPoints.sorted())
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
