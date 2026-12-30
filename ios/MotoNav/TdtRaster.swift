import UIKit

/// 卫星图（样式 10）底图：恢复上游早期 422fb73 的天地图 img_w 管线。
/// 版本：跟随 App 版本（见 Config.swift）；和安卓版 TdtRaster.kt 一样
///
/// 天地图图片地图：
/// 1. 下载当前位置附近的天地图矢量底图小图片（不带文字标注的 vec_w 图层，16 级，每张 256 像素），
///    下载过的存在手机缓存里，下次经过直接用。
/// 2. 按我们的坐标（高德坐标、北朝上、每像素 2 米）重新取样拼成一大张，
///    同时把天地图的 WGS-84 坐标换算成高德坐标，保证和导航路线对齐。
/// 3. 把每个像素的颜色归成 4 类（街区 / 道路 / 绿地 / 水面），压缩后发给圆屏。
/// 卫星图风格：改下天地图卫星照片（img_w），压成 16 色连同调色板发给圆屏。
/// 这里的函数都是同步的（会等网络），只在 MapFeeder 的后台队列里调用。
enum TdtRaster {
    static let Z = 16                       // 普通矢量瓦片级别：16 级约 2 米/像素
    static let SAT_Z = 16                   // 0.16.2.259：卫星图回正 Z=16（1600m 仅 16~25 张瓦片，秒下绝不超限/限流）
    static let MPP = 2.0                    // 普通底图输出每像素多少米
    static let SAT_MPP = 2.0                // 0.16.2.259：1600m 覆盖（half=800m → 800² 原生 2.0m/px，与 AmapCaptureHost 1:1 对齐）

    struct Result { let bytes: Data; let tiles: Int; let fromCache: Int }

    struct Fail: LocalizedError {
        let msg: String
        init(_ m: String) { msg = m }
        var errorDescription: String? { msg }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 10      // 卫星瓦片单张超时缩短，慢网不再拖住整块换图
        c.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: c)
    }()

    private static func cacheFile(_ x: Int, _ y: Int, _ layer: String, z: Int = Z) -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(layer == "vec_w" ? "tdt" : "tdt_\(layer)")
            .appendingPathComponent("\(z)/\(x)/\(y).png")
    }

    /// 图片 → size×size 像素（0xRRGGBB）
    private static func decodeTile(_ data: Data, size: Int) -> [UInt32]? {
        guard let img = UIImage(data: data)?.cgImage else { return nil }
        var px = [UInt32](repeating: 0, count: size * size)
        let ok: Bool = px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        if !ok { return nil }
        for i in 0..<px.count { px[i] &= 0xFFFFFF }      // 32 位小端 + 跳过第一字节 = 0xXXRRGGBB
        return px
    }

    private static func decode(_ data: Data) -> [UInt32]? { decodeTile(data, size: 256) }

    /// 下载一批瓦片（先查缓存，没有的同时下载），返回每张的像素。
    /// 卫星瓦片偶发单张 403/超时；单张失败时用已成功瓦片的平均色补成连续地面色，
    /// 不再让整块地图被丢弃（否则旧图很快驶出边界、屏幕上方露白）。只有整批失败才抛错。
    private static func fetchTiles(_ list: [(x: Int, y: Int)], layer: String, key: String, z: Int = Z) throws -> (px: [[UInt32]], fromCache: Int) {
        if key.isEmpty { throw Fail("没填天地图 key（在 App 的「Key 设置」里填）") }
        var out = [[UInt32]?](repeating: nil, count: list.count)
        var hits = 0
        var err: String?
        let lock = NSLock()
        let group = DispatchGroup()
        for (i, t) in list.enumerated() {
            let file = cacheFile(t.x, t.y, layer, z: z)
            if let d = try? Data(contentsOf: file), d.count > 100, let px = decode(d),
               (layer != "img_w" || !SatelliteRaster.isBlankOrUniform(px)) { out[i] = px; hits += 1; continue }
            let url = URL(string: "https://t\((t.x + t.y) & 7).tianditu.gov.cn/DataServer?T=\(layer)&x=\(t.x)&y=\(t.y)&l=\(z)&tk=\(key)")!
            var req = URLRequest(url: url)
            // 不能带浏览器标识（Mozilla），否则天地图把它当成网页访问，服务端 key 会被拒绝（错误 301013）
            req.setValue("MotoNav/iOS", forHTTPHeaderField: "User-Agent")
            group.enter()
            session.dataTask(with: req) { data, resp, e in
                defer { group.leave() }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                let type = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? ""
                var px: [UInt32]?
                var msg: String?
                if let e = e { msg = e.localizedDescription }
                else if code != 200 || !type.hasPrefix("image") {
                    let body = String(data: (data ?? Data()).prefix(80), encoding: .utf8) ?? ""
                    msg = "天地图返回 \(code)：\(body.replacingOccurrences(of: "\n", with: " "))"
                } else if let d = data, let p = decode(d) {
                    if layer == "img_w" && SatelliteRaster.isBlankOrUniform(p) {
                        msg = "天地图返回空白卫星瓦片"
                    } else {
                        px = p
                        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? d.write(to: file)
                    }
                } else { msg = "瓦片图片解析失败" }
                lock.lock()
                if let p = px { out[i] = p } else if err == nil { err = msg }
                lock.unlock()
            }.resume()
        }
        group.wait()
        let ok = out.compactMap { $0 }
        guard !ok.isEmpty else { throw Fail(err ?? "瓦片全部下载失败") }
        var sr = 0, sg = 0, sb = 0, samples = 0
        for tile in ok {
            var i = 0
            while i < tile.count {
                let c = tile[i]
                sr += Int((c >> 16) & 255); sg += Int((c >> 8) & 255); sb += Int(c & 255)
                samples += 1; i += 64
            }
        }
        let fill: UInt32 = samples > 0
            ? (UInt32(sr / samples) << 16) | (UInt32(sg / samples) << 8) | UInt32(sb / samples)
            : 0x2A2F36
        let blank = [UInt32](repeating: fill, count: 256 * 256)
        return (out.map { $0 ?? blank }, hits)
    }

    /// 沿导航方向预取一块 Z=17 高清卫星瓦片到磁盘缓存（不生成位图、不发 BLE）。
    /// 换块时命中缓存可省掉整批网络请求，高速/锁屏时地图衔接明显更跟手。
    static func warmTiles(around f: MapGeo.Frame, cx: Double, cy: Double, half: Double, key: String) {
        if key.isEmpty { return }
        let g = grid(f, cx, cy, half, SAT_MPP, z: SAT_Z)
        if g.tw * g.th > 64 { return }
        _ = try? fetchTiles(tileList(g), layer: "img_w", key: key, z: SAT_Z)
    }

    // 经纬度（WGS-84）→ 指定缩放级全球像素坐标（Web 墨卡托）
    private static func worldPx(_ z: Int) -> Double { 256.0 * Double(1 << z) }
    private static func mx(_ lng: Double, z: Int = Z) -> Double { (lng + 180.0) / 360.0 * worldPx(z) }
    private static func my(_ lat: Double, z: Int = Z) -> Double {
        let r = lat * .pi / 180
        return (1.0 - log(tan(r) + 1.0 / cos(r)) / .pi) / 2.0 * worldPx(z)
    }

    /// 准备取样：每一列、每一行对应的全球像素坐标，以及要哪些瓦片
    private struct Grid { let n: Int; let x0: Int; let y0: Int; let col: [Double]; let row: [Double]; let tx0: Int; let ty0: Int; let tw: Int; let th: Int }

    private static func grid(_ f: MapGeo.Frame, _ cx: Double, _ cy: Double, _ half: Double, _ mpp: Double, z: Int = Z) -> Grid {
        let n = Int((2 * half / mpp).rounded())
        let x0 = Int((cx - half).rounded())              // 左上角（米）
        let y0 = Int((cy + half).rounded())
        // 高德坐标和天地图坐标（WGS-84）的偏移：几公里内几乎不变，取中心点的值
        let gLat = f.lat(cy), gLng = f.lng(cx)
        let w = MapGeo.gcjToWgs(gLat, gLng)
        let dLat = gLat - w.lat, dLng = gLng - w.lng
        let col = (0..<n).map { i in mx(f.lng(Double(x0) + (Double(i) + 0.5) * mpp) - dLng, z: z) }
        let row = (0..<n).map { j in my(f.lat(Double(y0) - (Double(j) + 0.5) * mpp) - dLat, z: z) }
        let tx0 = Int(floor(col[0] / 256)), tx1 = Int(floor(col[n - 1] / 256))
        let ty0 = Int(floor(row[0] / 256)), ty1 = Int(floor(row[n - 1] / 256))
        return Grid(n: n, x0: x0, y0: y0, col: col, row: row, tx0: tx0, ty0: ty0, tw: tx1 - tx0 + 1, th: ty1 - ty0 + 1)
    }

    private static func tileList(_ g: Grid) -> [(x: Int, y: Int)] {
        var l: [(x: Int, y: Int)] = []
        for ty in g.ty0..<(g.ty0 + g.th) { for tx in g.tx0..<(g.tx0 + g.tw) { l.append((tx, ty)) } }
        return l
    }

    /// 0.16.2.260：升级免 Key 高德 HTTP 无字高清底图（wprd0x style=7&scl=2&ltype=3 z=15，512×512 纯道路/绿地/水系零文字零图标，
    /// 仅 9 张瓦片即可覆盖 2400m×2400m@2m/px，国内 CDN 0.4s 极速直连且锁屏 100% 可用，原生 GCJ-02 零偏移）
    static func buildAmapHttp(_ f: MapGeo.Frame, cx: Double, cy: Double, half: Double) throws -> Result {
        let n = Int((2 * half / MPP).rounded())
        let x0 = Int((cx - half).rounded())
        let y0 = Int((cy + half).rounded())
        let z = 15
        let tsz = 512.0
        let nTiles = Double(1 << z)
        func mx512(_ lng: Double) -> Double { (lng + 180.0) / 360.0 * nTiles * tsz }
        func my512(_ lat: Double) -> Double {
            let s = sin(lat * .pi / 180.0)
            return (0.5 - log((1.0 + s) / (1.0 - s)) / (4.0 * .pi)) * nTiles * tsz
        }
        let col = (0..<n).map { i in mx512(f.lng(Double(x0) + (Double(i) + 0.5) * MPP)) }
        let row = (0..<n).map { j in my512(f.lat(Double(y0) - (Double(j) + 0.5) * MPP)) }
        let tx0 = Int(floor(col[0] / tsz)), tx1 = Int(floor(col[n - 1] / tsz))
        let ty0 = Int(floor(row[0] / tsz)), ty1 = Int(floor(row[n - 1] / tsz))
        let tw = tx1 - tx0 + 1, th = ty1 - ty0 + 1
        if tw * th > 49 { throw Fail("需要的高德瓦片太多（\(tw * th)）") }
        var list: [(x: Int, y: Int)] = []
        for ty in ty0..<(ty0 + th) { for tx in tx0..<(tx0 + tw) { list.append((tx, ty)) } }
        var out = [[UInt32]?](repeating: nil, count: list.count)
        var hits = 0
        var err: String?
        let lock = NSLock()
        let group = DispatchGroup()
        let cacheRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("amap_http_l3/\(z)")
        for (i, t) in list.enumerated() {
            let file = cacheRoot.appendingPathComponent("\(t.x)/\(t.y).png")
            if let d = try? Data(contentsOf: file), d.count > 100, let px = decodeTile(d, size: 512) { out[i] = px; hits += 1; continue }
            let host = ((t.x + t.y) & 3) + 1
            let url = URL(string: "https://wprd0\(host).is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=1&style=7&scl=2&ltype=3&x=\(t.x)&y=\(t.y)&z=\(z)")!
            var req = URLRequest(url: url)
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
            group.enter()
            session.dataTask(with: req) { data, resp, e in
                defer { group.leave() }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                var px: [UInt32]?
                var msg: String?
                if let e = e { msg = e.localizedDescription }
                else if code != 200 { msg = "高德 HTTP 瓦片返回 \(code)" }
                else if let d = data, let p = decodeTile(d, size: 512) {
                    px = p
                    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? d.write(to: file)
                } else { msg = "高德 HTTP 瓦片解析失败" }
                lock.lock()
                if let p = px { out[i] = p } else if err == nil { err = msg }
                lock.unlock()
            }.resume()
        }
        group.wait()
        let ok = out.compactMap { $0 }
        guard !ok.isEmpty else { throw Fail(err ?? "高德 HTTP 瓦片下载失败") }
        let blank = [UInt32](repeating: 0xF5F3EC, count: 512 * 512)
        let tiles = out.map { $0 ?? blank }
        var raw = [UInt32](repeating: 0, count: n * n)
        raw.withUnsafeMutableBufferPointer { r in
            for j in 0..<n {
                let py = row[j]
                let ty = Int(floor(py / tsz)) - ty0
                let iy = min(511, max(0, Int(py - Double(ty + ty0) * tsz)))
                for i in 0..<n {
                    let pxx = col[i]
                    let tx = Int(floor(pxx / tsz)) - tx0
                    let ix = min(511, max(0, Int(pxx - Double(tx + tx0) * tsz)))
                    r[j * n + i] = tiles[ty * tw + tx][iy * 512 + ix]
                }
            }
        }
        let idx2 = MapGeo.classifyAmapBase(raw, w: n, h: n)
        let bytes = MapGeo.encodeRaster(frameId: f.id, x0: x0, y0: y0, w: n, h: n, mmPerPx: Int(MPP * 1000), idx: idx2)
        if bytes.count > 480_000 { throw Fail("压缩后 \(bytes.count / 1024) KB，超过圆屏缓冲") }
        return Result(bytes: bytes, tiles: tw * th, fromCache: hits)
    }

    /// 生成以 (cx, cy)（平面米坐标）为中心、半边长 half 米的图片地图
    static func build(_ f: MapGeo.Frame, cx: Double, cy: Double, half: Double, key: String) throws -> Result {
        let g = grid(f, cx, cy, half, MPP)
        let n = g.n
        if g.tw * g.th > 120 { throw Fail("需要的瓦片太多（\(g.tw * g.th)）") }
        let (tiles, hits) = try fetchTiles(tileList(g), layer: "vec_w", key: key)
        // 重新取样
        var raw = [UInt32](repeating: 0, count: n * n)
        raw.withUnsafeMutableBufferPointer { r in
            for j in 0..<n {
                let py = g.row[j]
                let ty = Int(floor(py / 256)) - g.ty0
                let iy = min(255, max(0, Int(py - Double(ty + g.ty0) * 256.0)))
                for i in 0..<n {
                    let pxx = g.col[i]
                    let tx = Int(floor(pxx / 256)) - g.tx0
                    let ix = min(255, max(0, Int(pxx - Double(tx + g.tx0) * 256.0)))
                    r[j * n + i] = tiles[ty * g.tw + tx][iy * 256 + ix]
                }
            }
        }
        // 颜色归类（同样的颜色只算一次）
        let bg = MapGeo.backgroundLum(raw)
        var idx = [UInt8](repeating: 0, count: n * n)
        var cache: [UInt32: UInt8] = [:]
        for k in 0..<raw.count {
            let c = raw[k]
            if let v = cache[c] { idx[k] = v } else { let v = MapGeo.classifyPixel(c, bg); cache[c] = v; idx[k] = v }
        }
        let idx2 = MapGeo.dilateRoads(MapGeo.cleanRaster(idx, w: n, h: n), w: n, h: n)   // 先清理杂点再加粗道路
        let bytes = MapGeo.encodeRaster(frameId: f.id, x0: g.x0, y0: g.y0, w: n, h: n, mmPerPx: Int(MPP * 1000), idx: idx2)
        if bytes.count > 480_000 { throw Fail("压缩后 \(bytes.count / 1024) KB，超过圆屏缓冲") }
        return Result(bytes: bytes, tiles: g.tw * g.th, fromCache: hits)
    }

    /// 卫星图：下载天地图卫星照片（img_w），按我们的坐标重新取样，稍微模糊一下（去掉噪点，压缩得更小），
    /// 再挑出最有代表性的 16 种颜色（k 均值），每个像素换成最接近的那种，连同调色板一起发给圆屏。
    static func buildSat(_ f: MapGeo.Frame, cx: Double, cy: Double, half: Double, key: String) throws -> Result {
        let g = grid(f, cx, cy, half, SAT_MPP, z: SAT_Z)
        let n = g.n
        if g.tw * g.th > 64 { throw Fail("需要的卫星瓦片太多（\(g.tw * g.th)）") }
        let (tiles, hits) = try fetchTiles(tileList(g), layer: "img_w", key: key, z: SAT_Z)
        func px(_ gx: Double, _ gy: Double) -> UInt32 {
            let tx = Int(floor(gx / 256)) - g.tx0, ty = Int(floor(gy / 256)) - g.ty0
            let ix = min(255, max(0, Int(gx - Double(tx + g.tx0) * 256.0)))
            let iy = min(255, max(0, Int(gy - Double(ty + g.ty0) * 256.0)))
            return tiles[min(g.th - 1, max(0, ty)) * g.tw + min(g.tw - 1, max(0, tx))][iy * 256 + ix]
        }
        // 0.16.2.248：直接 1:1 采样原图交给 SatelliteRaster.encodeAdaptive（去除 2×2 平均与 3×3 预模糊，保留道路/建筑锐度）
        var raw = [UInt32](repeating: 0xFF00_0000, count: n * n)
        for j in 0..<n {
            let row = j * n
            for i in 0..<n {
                raw[row + i] = 0xFF00_0000 | px(g.col[i], g.row[j])
            }
        }
        let bytes = try SatelliteRaster.encodeAdaptive(raw: raw, srcW: n, srcH: n, frameId: f.id, x0: g.x0, y0: g.y0, half: half, shouldCancel: { false })
        return Result(bytes: bytes, tiles: g.tw * g.th, fromCache: hits)
    }

    /// 0.16.2.256：免 Key 高德 HTTP 卫星瓦片（style=6，原生 GCJ-02 零偏移，锁屏后台 100% 可用），
    /// 作为国内卫星图在未填天地图 Key 或天地图 img_w 403/空瓦片时的自动主力兜底。
    static func buildAmapHttpSat(_ f: MapGeo.Frame, cx: Double, cy: Double, half: Double,
                                 shouldCancel: @escaping () -> Bool = { false }) throws -> Result {
        let mpp = SAT_MPP
        let sz = SAT_Z
        let n = Int((2 * half / mpp).rounded())
        let x0 = Int((cx - half).rounded())
        let y0 = Int((cy + half).rounded())
        let col = (0..<n).map { i in mx(f.lng(Double(x0) + (Double(i) + 0.5) * mpp), z: sz) }
        let row = (0..<n).map { j in my(f.lat(Double(y0) - (Double(j) + 0.5) * mpp), z: sz) }
        let tx0 = Int(floor(col[0] / 256)), tx1 = Int(floor(col[n - 1] / 256))
        let ty0 = Int(floor(row[0] / 256)), ty1 = Int(floor(row[n - 1] / 256))
        let g = Grid(n: n, x0: x0, y0: y0, col: col, row: row, tx0: tx0, ty0: ty0, tw: tx1 - tx0 + 1, th: ty1 - ty0 + 1)
        if g.tw * g.th > 64 { throw Fail("需要的高德卫星瓦片太多（\(g.tw * g.th)）") }
        let list = tileList(g)
        var out = [[UInt32]?](repeating: nil, count: list.count)
        var hits = 0
        var err: String?
        let lock = NSLock()
        let group = DispatchGroup()
        let cacheRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("amap_sat/\(sz)")
        for (i, t) in list.enumerated() {
            if shouldCancel() { throw MapProcessingError.cancelled }
            let file = cacheRoot.appendingPathComponent("\(t.x)/\(t.y).jpg")
            if let d = try? Data(contentsOf: file), d.count > 200, let px = decode(d),
               !SatelliteRaster.isBlankOrUniform(px) { out[i] = px; hits += 1; continue }
            let host = ((t.x + t.y) & 3) + 1
            let url = URL(string: "https://webst0\(host).is.autonavi.com/appmaptile?style=6&x=\(t.x)&y=\(t.y)&z=\(sz)")!
            var req = URLRequest(url: url)
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
            group.enter()
            session.dataTask(with: req) { data, resp, e in
                defer { group.leave() }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                var px: [UInt32]?
                var msg: String?
                if let e = e { msg = e.localizedDescription }
                else if code != 200 { msg = "高德卫星瓦片返回 \(code)" }
                else if let d = data, let p = decode(d), !SatelliteRaster.isBlankOrUniform(p) {
                    px = p
                    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? d.write(to: file)
                } else { msg = "高德卫星瓦片空白或解析失败" }
                lock.lock()
                if let p = px { out[i] = p } else if err == nil { err = msg }
                lock.unlock()
            }.resume()
        }
        group.wait()
        if shouldCancel() { throw MapProcessingError.cancelled }
        let ok = out.compactMap { $0 }
        guard !ok.isEmpty else { throw Fail(err ?? "高德卫星瓦片全部下载失败") }
        var sr = 0, sg = 0, sb = 0, samples = 0
        for tile in ok {
            var i = 0
            while i < tile.count {
                let c = tile[i]
                sr += Int((c >> 16) & 255); sg += Int((c >> 8) & 255); sb += Int(c & 255)
                samples += 1; i += 64
            }
        }
        let fill: UInt32 = samples > 0
            ? (UInt32(sr / samples) << 16) | (UInt32(sg / samples) << 8) | UInt32(sb / samples)
            : 0x2A2F36
        let blank = [UInt32](repeating: fill, count: 256 * 256)
        let tiles = out.map { $0 ?? blank }
        var raw = [UInt32](repeating: 0xFF00_0000, count: n * n)
        for j in 0..<n {
            let py = g.row[j]
            let ty = min(g.th - 1, max(0, Int(floor(py / 256)) - g.ty0))
            let iy = min(255, max(0, Int(py - Double(ty + g.ty0) * 256.0)))
            let rowOff = j * n
            for i in 0..<n {
                let pxx = g.col[i]
                let tx = min(g.tw - 1, max(0, Int(floor(pxx / 256)) - g.tx0))
                let ix = min(255, max(0, Int(pxx - Double(tx + g.tx0) * 256.0)))
                raw[rowOff + i] = 0xFF00_0000 | tiles[ty * g.tw + tx][iy * 256 + ix]
            }
        }
        let bytes = try SatelliteRaster.encodeAdaptive(raw: raw, srcW: n, srcH: n, frameId: f.id, x0: g.x0, y0: g.y0, half: half, shouldCancel: shouldCancel)
        return Result(bytes: bytes, tiles: g.tw * g.th, fromCache: hits)
    }
}
