import Foundation
import UIKit
import MapKit
import CoreLocation

/// 国外导航底图（0.16.2.182 新增；国内高德/天地图链路完全不碰）。
/// Apple = MKMapSnapshotter（系统 SDK 截图，免 key）；Google = Static Maps HTTP（可后台预取、免 Pod）。
/// 两者都转 16 色 palette RasterPacket，走现有 TYPE_RASTER 推屏 + RouteOfflineMaps 沿线预取缓存。
/// 切后台后读缓存 → 图不断。国际坐标 WGS-84：MapKit / Google 都是 WGS-84，不做任何 GCJ 转换。
enum OverseasRaster {
    struct Fail: LocalizedError {
        let msg: String
        init(_ m: String) { msg = m }
        var errorDescription: String? { msg }
    }

    static let tilePx = 1200                // 固件协议固定 1200×1200 / 2000mm每px（2m/px），2400m 见方
    static let halfMeters = 1200.0
    private static let lease = NSLock()     // 快照串行，避免资源争用

    /// 生成一块底图包。截图本身须在前台触发（切后台靠缓存，不调用本函数）。
    static func build(_ f: MapGeo.Frame, cx: Double, cy: Double, provider: OverseasProvider,
                      shouldCancel: @escaping () -> Bool) throws -> Data {
        precondition(!Thread.isMainThread)
        while !lease.try() { if shouldCancel() { throw MapProcessingError.cancelled }; Thread.sleep(forTimeInterval: 0.05) }
        defer { lease.unlock() }
        let centerLat = f.lat(cy), centerLng = f.lng(cx)
        let raw: (pixels: [UInt32], w: Int, h: Int)
        switch provider {
        case .apple:
            raw = try appleSnapshot(lat: centerLat, lng: centerLng, meters: halfMeters * 2, shouldCancel: shouldCancel)
        case .google:
            raw = try googleStatic(lat: centerLat, lng: centerLng, meters: halfMeters * 2, shouldCancel: shouldCancel)
        }
        guard !shouldCancel() else { throw MapProcessingError.cancelled }
        let grid = try resample(raw.pixels, w: raw.w, h: raw.h, to: tilePx)
        // 16 色量化，保留真实配色（固件 palette 模式按索引查 RGB565，不套高德语义色表）
        let q = MapStyles.original(grid)
        let x0 = Int((cx - halfMeters).rounded()), y0 = Int((cy + halfMeters).rounded())
        let packet = MapGeo.encodeRaster(frameId: f.id, x0: x0, y0: y0,
                                         w: tilePx, h: tilePx, mmPerPx: 2000,
                                         idx: q.indices, pal: q.palette)
        guard RasterPacket.valid(packet) else { throw Fail("国外底图编码失败") }
        return packet
    }

    // MARK: - Apple MKMapSnapshotter（系统 SDK 截图，免 key）

    private static func appleSnapshot(lat: Double, lng: Double, meters: Double,
                                      shouldCancel: @escaping () -> Bool) throws -> (pixels: [UInt32], w: Int, h: Int) {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<(pixels: [UInt32], w: Int, h: Int), Error> = .failure(Fail("快照未完成"))
        DispatchQueue.main.async {
            guard !shouldCancel() else { sem.signal(); return }
            let opts = MKMapSnapshotter.Options()
            opts.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                                             latitudinalMeters: meters, longitudinalMeters: meters)
            opts.scale = 1.0
            opts.size = CGSize(width: tilePx, height: tilePx)
            let snap = MKMapSnapshotter(options: opts)
            snap.start { snapshot, error in
                defer { sem.signal() }
                if let error = error { result = .failure(error); return }
                guard let image = snapshot?.image, let cg = image.cgImage else { result = .failure(Fail("Apple 快照无图像")); return }
                result = Result { try decodePixels(cg) }
            }
        }
        return try wait(sem, result, shouldCancel: shouldCancel, label: "Apple 快照")
    }

    // MARK: - Google Static Maps（HTTP，可后台预取，免 Pod）

    private static func googleStatic(lat: Double, lng: Double, meters: Double,
                                     shouldCancel: @escaping () -> Bool) throws -> (pixels: [UInt32], w: Int, h: Int) {
        let key = Settings.shared.googleKeyInUse
        guard !key.isEmpty else { throw Fail("请先填写 Google Maps API Key") }
        let zoom = googleZoom(for: meters, lat: lat)
        var comp = URLComponents(string: "https://maps.googleapis.com/maps/api/staticmap")!
        comp.queryItems = [
            .init(name: "center", value: "\(lat),\(lng)"),
            .init(name: "zoom", value: "\(zoom)"),
            .init(name: "size", value: "640x640"),
            .init(name: "maptype", value: "roadmap"),
            .init(name: "scale", value: "1"),
            .init(name: "key", value: key),
        ]
        guard let url = comp.url else { throw Fail("Google 静态图地址无效") }
        var req = URLRequest(url: url); req.timeoutInterval = 20
        let data = try fetchSync(req, shouldCancel: shouldCancel)
        guard let image = UIImage(data: data), let cg = image.cgImage else {
            throw Fail("Google 静态图无图像（检查 Key 是否启用 Static Maps API）")
        }
        return try decodePixels(cg)
    }

    private static func fetchSync(_ req: URLRequest, shouldCancel: @escaping () -> Bool) throws -> Data {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<Data, Error> = .failure(Fail("下载未完成"))
        URLSession.shared.dataTask(with: req) { data, response, error in
            defer { sem.signal() }
            if let error = error { result = .failure(error); return }
            guard let data = data, (response as? HTTPURLResponse)?.statusCode == 200 else {
                result = .failure(Fail("Google 静态图请求失败")); return
            }
            result = .success(data)
        }.resume()
        return try wait(sem, result, shouldCancel: shouldCancel, label: "Google 静态图")
    }

    private static func wait<T>(_ sem: DispatchSemaphore, _ result: Result<T, Error>,
                                shouldCancel: @escaping () -> Bool, label: String) throws -> T {
        var elapsed = 0.0
        while sem.wait(timeout: .now() + 0.15) == .timedOut {
            if shouldCancel() { throw MapProcessingError.cancelled }
            elapsed += 0.15
            if elapsed > 30 { throw Fail("\(label)超时") }
        }
        return try result.get()
    }

    private static func googleZoom(for meters: Double, lat: Double) -> Int {
        // 256px tile：每像素米数 = 156543·cos(lat) / 2^z；目标 meters/640（静态图边长 640）。
        let target = meters / 640.0
        let z = log2(156543.03392 * cos(lat * .pi / 180) / max(0.001, target))
        return Int(max(1, min(21, z.rounded())))
    }

    // MARK: - 像素解码 + 重采样

    private static func decodePixels(_ cg: CGImage) throws -> (pixels: [UInt32], w: Int, h: Int) {
        let w = cg.width, h = cg.height
        guard w > 0, h > 0, w <= 4096, h <= 4096 else { throw Fail("快照尺寸异常 \(w)x\(h)") }
        var pixels = [UInt32](repeating: 0, count: w * h)
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw Fail("快照像素解码失败") }
        return (pixels, w, h)
    }

    /// 最近邻缩放到 tilePx×tilePx（与固件渲染一致，避免额外模糊）。
    private static func resample(_ pixels: [UInt32], w: Int, h: Int, to size: Int) throws -> [UInt32] {
        guard pixels.count == w * h, w > 0, h > 0 else { throw Fail("快照像素数不符") }
        var out = [UInt32](repeating: 0, count: size * size)
        for y in 0..<size {
            let sy = min(h - 1, y * h / size)
            for x in 0..<size {
                let sx = min(w - 1, x * w / size)
                out[y * size + x] = pixels[sy * w + sx]
            }
        }
        return out
    }
}
