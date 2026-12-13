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
    /// 返回实际出图的源——双源回退后调用方要如实显示，不能拿用户所选的源糊弄。
    static func build(_ f: MapGeo.Frame, cx: Double, cy: Double, provider: OverseasProvider,
                      shouldCancel: @escaping () -> Bool) throws -> (packet: Data, used: OverseasProvider) {
        precondition(!Thread.isMainThread)
        while !lease.try() { if shouldCancel() { throw MapProcessingError.cancelled }; Thread.sleep(forTimeInterval: 0.05) }
        defer { lease.unlock() }
        let centerLat = f.lat(cy), centerLng = f.lng(cx)
        // 0.16.2.191：固件 3D 透视视野半径 ×1.9，取景同步放大（协议固定 1200×1200 单元，
        // mmPerPx 翻倍保持 4800m 见方；路线/路网按包头 mm/px 映射，对齐不受影响）。
        let t3d = Settings.shared.overseasRound3D
        let half = t3d ? 2400.0 : 1200.0
        let mmPerPx = t3d ? 4000 : 2000
        let x0 = Int((cx - half).rounded()), y0 = Int((cy + half).rounded())
        // 首选源失败时自动换另一家：Google Static 可能没启用/被墙，Apple 快照也可能超时。
        // 0.16.2.191：回退缓存带 8 分钟过期——之前一次失败就本次运行永久锁 Apple，用户选了
        // Google 也完全看不到；现在 8 分钟后回头重试所选源，且实际用的源会如实显示。
        let key = provider.rawValue
        var order = [provider, provider == .apple ? .google : .apple]
        if let c = resolvedProvider[key], Date().timeIntervalSince(c.at) < 480 {
            order = [c.p, c.p == .apple ? .google : .apple]
        }
        var failures: [String] = []
        for p in order {
            if shouldCancel() { throw MapProcessingError.cancelled }
            do {
                let raw = try snapshot(p, lat: centerLat, lng: centerLng, meters: half * 2,
                                       shouldCancel: shouldCancel)
                guard !shouldCancel() else { throw MapProcessingError.cancelled }
                let packet = try encodeAdaptive(raw: raw, frameId: f.id, x0: x0, y0: y0,
                                                mmPerPx: mmPerPx,
                                                shouldCancel: shouldCancel)
                guard RasterPacket.valid(packet) else { throw Fail("国外底图编码失败") }
                resolvedProvider[key] = (p, Date())
                return (packet, p)
            } catch {
                if let m = error as? MapProcessingError, case .cancelled = m { throw error }
                failures.append("\(p.label)：\(error.localizedDescription)")
            }
        }
        throw Fail("国外底图失败（" + failures.joined(separator: "；") + "）")
    }

    /// 本次运行里已经验证可用的底图源；key = 用户选择的源，value = 实际出图的源 + 时间戳（8 分钟过期重试）。
    private static var resolvedProvider: [Int: (p: OverseasProvider, at: Date)] = [:]

    private static func snapshot(_ provider: OverseasProvider, lat: Double, lng: Double, meters: Double,
                                 shouldCancel: @escaping () -> Bool) throws -> (pixels: [UInt32], w: Int, h: Int) {
        switch provider {
        case .apple:
            return try appleSnapshot(lat: lat, lng: lng, meters: meters, shouldCancel: shouldCancel)
        case .google:
            return try googleStatic(lat: lat, lng: lng, meters: meters, shouldCancel: shouldCancel)
        }
    }

    // MARK: - 自适应 16 色编码

    /// 真实街道图的 16 色量化噪声很大：1200×1200 原样 RLE 常到 600 KB，
    /// 既超过 iOS 的 480 KB 校验，也远超固件 500 KB 上限；即使勉强通过，BLE 也传不完。
    /// 这里按「先降采样 + 轻中值」逐级压缩，优先保住道路与色块，把包稳在 190 KB 内。
    private struct DetailLevel { let grid: Int; let mode: Int }
    private static let maxPacketBytes = 190_000
    private static let hardPacketBytes = 470_000
    private static let levels = [
        DetailLevel(grid: 600, mode: 0),
        DetailLevel(grid: 600, mode: 1),
        DetailLevel(grid: 600, mode: 2),
        DetailLevel(grid: 400, mode: 1),
        DetailLevel(grid: 400, mode: 2),
        DetailLevel(grid: 300, mode: 2),
    ]

    private static func encodeAdaptive(raw: (pixels: [UInt32], w: Int, h: Int),
                                       frameId: Int, x0: Int, y0: Int, mmPerPx: Int,
                                       shouldCancel: () -> Bool) throws -> Data {
        // 0.16.2.191：恢复路名（.190 按当时拍板擦掉了），发虚问题用增强版文字增黑+笔画加粗修。
        let cleaned = boostText(raw.pixels, w: raw.w, h: raw.h)
        var cached600: (grid: Int, quant: (indices: [UInt8], palette: [Int]))?
        var last: Data?
        for level in levels {
            if shouldCancel() { throw MapProcessingError.cancelled }
            let quant: (indices: [UInt8], palette: [Int])
            if level.grid == 600, let cached = cached600 {
                quant = cached.quant
            } else {
                let grid = blockAverage(cleaned, w: raw.w, h: raw.h, to: level.grid)
                guard grid.count == level.grid * level.grid else { throw Fail("国外底图缩放失败") }
                // 16 色量化，保留真实配色（固件 palette 模式按索引查 RGB565，不套高德语义色表）
                quant = MapStyles.original(grid)
                if level.grid == 600 { cached600 = (level.grid, quant) }
            }
            var idx = quant.indices
            if level.mode > 0 { idx = modeFilter(idx, size: level.grid, radius: level.mode) }
            let scaled = expand(idx, from: level.grid, to: tilePx)
            let packet = MapGeo.encodeRaster(frameId: frameId, x0: x0, y0: y0,
                                             w: tilePx, h: tilePx, mmPerPx: mmPerPx,
                                             idx: scaled, pal: quant.palette)
            if packet.count <= maxPacketBytes, RasterPacket.valid(packet) { return packet }
            last = packet
        }
        if let last, last.count <= hardPacketBytes, RasterPacket.valid(last) { return last }
        throw Fail("国外底图压缩后过大（\(last?.count ?? 0) 字节）")
    }

    /// 0.16.2.191：路名增黑 + 笔画加粗（取代 .190 的擦除，修「模糊发淡」的根因）。
    /// 街名是图上最暗且低饱和的细笔画。2048px 快照降到 600 格时每格平均 ~12px，
    /// 细笔画只占格内约 1/4，平均后被洗成淡灰、16 色量化时占不到深色槽 → 圆屏上发虚。
    /// 两步对策：①文字像素压到近黑（18,20,26），把笔画与背景的反差拉到最大；
    /// ②文字像素 1px 8 邻域膨胀加粗，格内文字占比接近翻倍，平均后仍是深色块。
    /// 判定阈值与 .190 擦除一致（暗于背景中位亮度 55% + 低饱和）；占比异常（>25%）放弃防误杀。
    private static func boostText(_ pixels: [UInt32], w: Int, h: Int) -> [UInt32] {
        guard w > 0, h > 0, pixels.count == w * h, pixels.count >= 256 else { return pixels }
        var lums = [UInt32](); lums.reserveCapacity(pixels.count / 16 + 1)
        var i = 0
        while i < pixels.count {
            let p = pixels[i]
            lums.append(((p >> 16) & 255) * 54 + ((p >> 8) & 255) * 183 + (p & 255) * 19)
            i += 16
        }
        lums.sort()
        let bg = lums[lums.count / 2]                       // 0..255*256 加权亮度
        let threshold = bg * 55 / 100
        guard threshold > 0 else { return pixels }
        let n = pixels.count
        var mask = [Bool](repeating: false, count: n)
        var maskCount = 0
        for k in 0..<n {
            let p = pixels[k]
            let r = Int((p >> 16) & 255), g = Int((p >> 8) & 255), b = Int(p & 255)
            let lum = r * 54 + g * 183 + b * 19
            let sat = max(r, max(g, b)) - min(r, min(g, b))
            if lum < threshold && sat < 42 { mask[k] = true; maskCount += 1 }
        }
        guard maskCount > 0, maskCount * 4 < n else { return pixels }
        let dark = UInt32(0xFF00_0000) | (UInt32(18) << 16) | (UInt32(20) << 8) | UInt32(26)
        var out = pixels
        for k in 0..<n where mask[k] {
            let x = k % w, y = k / w
            out[k] = dark
            let x0 = max(0, x - 1), x1 = min(w - 1, x + 1)
            let y0 = max(0, y - 1), y1 = min(h - 1, y + 1)
            var yy = y0
            while yy <= y1 {
                let row = yy * w
                var xx = x0
                while xx <= x1 { out[row + xx] = dark; xx += 1 }
                yy += 1
            }
        }
        return out
    }

    private static func blockAverage(_ pixels: [UInt32], w: Int, h: Int, to n: Int) -> [UInt32] {
        guard w > 0, h > 0, n > 0, pixels.count == w * h else { return [] }
        var out = [UInt32](repeating: UInt32(0xFF00_0000), count: n * n)
        for y in 0..<n {
            let y0 = y * h / n, y1 = min(h, max(y0 + 1, (y + 1) * h / n))
            for x in 0..<n {
                let x0 = x * w / n, x1 = min(w, max(x0 + 1, (x + 1) * w / n))
                var r = 0, g = 0, b = 0, count = 0
                for yy in y0..<y1 {
                    let row = yy * w
                    for xx in x0..<x1 {
                        let p = pixels[row + xx]
                        r += Int((p >> 16) & 255); g += Int((p >> 8) & 255); b += Int(p & 255)
                        count += 1
                    }
                }
                if count == 0 { continue }
                out[y * n + x] = UInt32(0xFF00_0000)
                    | (UInt32(r / count) << 16)
                    | (UInt32(g / count) << 8)
                    | UInt32(b / count)
            }
        }
        return out
    }

    /// 3×3 / 5×5 众数滤波：抹掉抗锯齿与文字边缘的单像素噪点，RLE 才会明显变短。
    private static func modeFilter(_ idx: [UInt8], size: Int, radius r: Int) -> [UInt8] {
        guard r > 0, size > 2 * r, idx.count == size * size else { return idx }
        var out = idx
        var counts = [Int](repeating: 0, count: 16)
        for y in r..<(size - r) {
            for x in r..<(size - r) {
                for k in 0..<16 { counts[k] = 0 }
                for dy in -r...r {
                    let row = (y + dy) * size
                    for dx in -r...r { counts[Int(idx[row + x + dx] & 15)] += 1 }
                }
                let original = Int(idx[y * size + x] & 15)
                var best = original, bestCount = counts[original]
                for k in 0..<16 where counts[k] > bestCount { best = k; bestCount = counts[k] }
                out[y * size + x] = UInt8(best)
            }
        }
        return out
    }

    /// 把低分辨率网格按块放大回固件固定的 1200×1200（最近邻，不额外产生颜色）。
    private static func expand(_ idx: [UInt8], from grid: Int, to size: Int) -> [UInt8] {
        guard grid > 0, idx.count == grid * grid else { return [] }
        if grid == size { return idx }
        var out = [UInt8](repeating: 0, count: size * size)
        for y in 0..<size {
            let row = min(grid - 1, y * grid / size) * grid
            let outRow = y * size
            for x in 0..<size {
                out[outRow + x] = idx[row + min(grid - 1, x * grid / size)]
            }
        }
        return out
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
            // 0.16.2.186：scale=2 输出 2048px——街名文字像素翻倍，降采样后笔画仍成块，
            // 量化后文字才不会洗成灰雾（1024 实拍文字发虚）。快照失败会走双源回退。
            opts.scale = 2.0
            opts.size = CGSize(width: 1024, height: 1024)
            opts.mapType = .standard
            let snap = MKMapSnapshotter(options: opts)
            snap.start { snapshot, error in
                defer { sem.signal() }
                if let error = error { result = .failure(error); return }
                guard let image = snapshot?.image, let cg = image.cgImage else { result = .failure(Fail("Apple 快照无图像")); return }
                result = Result { try decodePixels(cg) }
            }
        }
        return try wait(sem, { result }, shouldCancel: shouldCancel, label: "Apple 快照", timeout: 15)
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
            .init(name: "scale", value: "2"),     // 返回 1280×1280，地理范围不变，路网更清楚
            // 0.16.2.191：恢复路名标签（.190 曾服务端去除；发虚由 boostText 管线修）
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
            let http = response as? HTTPURLResponse
            guard http?.statusCode == 200, let data else {
                let code = http?.statusCode ?? 0
                let body = data.flatMap { String(data: $0, encoding: .utf8) }?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let detail = body.isEmpty ? "" : "：" + String(body.prefix(180))
                result = .failure(Fail("Google 静态图 HTTP \(code)\(detail)"))
                return
            }
            result = .success(data)
        }.resume()
        return try wait(sem, { result }, shouldCancel: shouldCancel, label: "Google 静态图")
    }

    /// get 是闭包而非值：异步回调改的是外层 result 变量，若按值传参，wait 读到的永远是
    /// 调用瞬间的初始失败值（"下载未完成"/"快照未完成"），成功结果会被无条件丢弃。
    private static func wait<T>(_ sem: DispatchSemaphore, _ get: @escaping () -> Result<T, Error>,
                                shouldCancel: @escaping () -> Bool, label: String,
                                timeout: Double = 30) throws -> T {
        var elapsed = 0.0
        while sem.wait(timeout: .now() + 0.15) == .timedOut {
            if shouldCancel() { throw MapProcessingError.cancelled }
            elapsed += 0.15
            if elapsed > timeout { throw Fail("\(label)超时") }
        }
        return try get().get()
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

}
