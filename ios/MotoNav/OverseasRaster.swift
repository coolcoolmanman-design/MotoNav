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
        // 0.16.2.194：严格按海外源执行，彻底取消 8 分钟 Apple↔Google 自动回退；
        // 仅 Apple 3D 走 4000mm/px，Google 走标准 2000mm/px（与 Settings.overseasRound3DEffective 对齐）。
        let t3d = Settings.shared.overseasRound3DEffective
        let half = t3d ? 2400.0 : 1200.0
        let mmPerPx = t3d ? 4000 : 2000
        let x0 = Int((cx - half).rounded()), y0 = Int((cy + half).rounded())
        if shouldCancel() { throw MapProcessingError.cancelled }
        let raw = try snapshot(provider, lat: centerLat, lng: centerLng, meters: half * 2,
                               shouldCancel: shouldCancel)
        guard !shouldCancel() else { throw MapProcessingError.cancelled }
        let packet = try encodeAdaptive(raw: raw, provider: provider, frameId: f.id, x0: x0, y0: y0,
                                        mmPerPx: mmPerPx,
                                        shouldCancel: shouldCancel)
        guard RasterPacket.valid(packet) else { throw Fail("\(provider.label)底图编码失败") }
        return (packet, provider)
    }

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
                                       provider: OverseasProvider,
                                       frameId: Int, x0: Int, y0: Int, mmPerPx: Int,
                                       shouldCancel: () -> Bool) throws -> Data {
        // 0.16.2.194 方案 A（纯净无字路网）：
        // - Google 源已通过服务端 labels:off 拿到 100% 纯净无字底图，直接量化；
        // - Apple 源用道路保持型去字修补（eraseTextInpaint），彻底抹掉旋转发糊的嵌入式路名。
        let cleaned = (provider == .apple) ? eraseTextInpaint(raw.pixels, w: raw.w, h: raw.h) : raw.pixels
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

    /// 0.16.2.194 方案 A（Apple 源道路保持型去字修补）：
    /// 嵌入式路名是地图上最暗且低饱和的细笔画（暗于背景中位亮度 62% 且饱和度低）。
    /// 检测文字像素及其 1px 抗锯齿光晕后，用周围 ±5px 范围内最近的非文字背景/道路像素无缝填平，
    /// 既彻底消除旋转发糊的黑块，又保持道路和街区完整，且 RLE 压缩包直降 40%+。
    private static func eraseTextInpaint(_ pixels: [UInt32], w: Int, h: Int) -> [UInt32] {
        guard w > 8, h > 8, pixels.count == w * h else { return pixels }
        var lums = [UInt32](); lums.reserveCapacity(pixels.count / 16 + 1)
        var i = 0
        while i < pixels.count {
            let p = pixels[i]
            lums.append(((p >> 16) & 255) * 54 + ((p >> 8) & 255) * 183 + (p & 255) * 19)
            i += 16
        }
        lums.sort()
        let bg = lums[lums.count / 2]
        let threshold = bg * 62 / 100
        guard threshold > 0 else { return pixels }
        let n = pixels.count
        var mask = [Bool](repeating: false, count: n)
        var maskCount = 0
        for k in 0..<n {
            let p = pixels[k]
            let r = Int((p >> 16) & 255), g = Int((p >> 8) & 255), b = Int(p & 255)
            let lum = r * 54 + g * 183 + b * 19
            let sat = max(r, max(g, b)) - min(r, min(g, b))
            if lum < threshold && sat < 45 { mask[k] = true; maskCount += 1 }
        }
        guard maskCount > 0, maskCount * 4 < n else { return pixels }
        // 1px 轻膨胀覆盖抗锯齿白/灰字边
        var dil = mask
        for y in 1..<(h - 1) {
            let row = y * w
            for x in 1..<(w - 1) {
                let k = row + x
                if !mask[k] && (mask[k - 1] || mask[k + 1] || mask[k - w] || mask[k + w]) {
                    dil[k] = true
                }
            }
        }
        var out = pixels
        let offsets = [(-4, 0), (4, 0), (0, -4), (0, 4), (-3, -3), (3, -3), (-3, 3), (3, 3), (-7, 0), (7, 0), (0, -7), (0, 7)]
        for y in 0..<h {
            let row = y * w
            for x in 0..<w {
                let k = row + x
                if !dil[k] { continue }
                var rs = 0, gs = 0, bs = 0, cnt = 0
                for (dx, dy) in offsets {
                    let nx = x + dx, ny = y + dy
                    if nx >= 0 && nx < w && ny >= 0 && ny < h {
                        let nk = ny * w + nx
                        if !dil[nk] {
                            let c = pixels[nk]
                            rs += Int((c >> 16) & 255); gs += Int((c >> 8) & 255); bs += Int(c & 255)
                            cnt += 1
                        }
                    }
                }
                if cnt > 0 {
                    out[k] = UInt32(0xFF00_0000) | (UInt32(rs / cnt) << 16) | (UInt32(gs / cnt) << 8) | UInt32(bs / cnt)
                }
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
            opts.pointOfInterestFilter = .excludingAll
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
            // 0.16.2.194 方案 A：服务端原生隐藏全部路名/POI 标签，输出 100% 纯净无字路网（RLE 直降 50%）
            .init(name: "style", value: "feature:all|element:labels|visibility:off"),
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
