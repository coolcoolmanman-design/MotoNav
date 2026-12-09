import Foundation

/// musicA.185 样式18「晨昏双景」m04 语义帧编码器（bulk type 14）。
/// 参照 S3-Gate FullColor.kt：把高德斜俯视截图逐像素分类成 16 类语义（楼顶/侧墙明暗/道路/绿地/路线…），
/// 按 16×16 分块 4bit 排布 + raw deflate，打包成 mapfc fmt2 帧。固件只查色换色 + 2D 仿射采样，
/// 立体明暗全在语义类别里。视角号 tok 固定为样式18 的 gtok（换昼夜配色不用重出）。
enum MapfcEncoder {
    static let bulkType = 14
    static let hdr = 44
    static let fmtCls4 = 2
    static let tile = 16

    // 语义类别（与 mapfc.h / FullColor.Cls 一致）
    enum Cls: UInt8 {
        case ground = 0, roadMinor, road, roadMain, roadEdge, green, water
        case roof, roofSp, sideLit, sideMid, sideDark, bldEdge, route, routeEdge, passed
    }

    // 高德源色（RGB888，与 FullColor.Src 一致）
    static let srcBlock  = 0xEBF3FA
    static let srcRoads  = [0xC4D2DC, 0xD0DFE8, 0xC2D0D9]
    static let srcGreen  = 0xAAED95
    static let srcWater  = 0x82DCFA
    static let srcRoof   = [0xDAE5EE, 0xEEDEE5]        // 普通楼顶 / 特殊(粉)楼顶
    static let srcSide   = [(0xCCD6DE, 0.5), (0xBAC3CA, 1.0), (0xDECFD6, 0.5)]
    static let srcRoute  = 0xFF00FF
    static let srcEdge   = 0x0000FF
    static let srcPassed = 0xFF0000

    // 帧元信息
    struct Meta {
        var tok: Int          // 视角号（样式18 固定）
        var frame: Int
        var xDm: Int32, yDm: Int32
        var lat: Double, lon: Double
        var bearing: Double
        var mmX: Int, mmY: Int
        var zoom: Float
        var tilt: Int
        var route: Bool
        var w: Int, h: Int, au: Int, av: Int
    }

    // MARK: - 源色 → 类别

    private struct Key { let rgb: Int; let cls: Cls }
    private static let clsKeys: [Key] = {
        var k: [Key] = [Key(rgb: srcBlock, cls: .ground), Key(rgb: srcGreen, cls: .green), Key(rgb: srcWater, cls: .water)]
        for (i, c) in srcRoads.enumerated() { k.append(Key(rgb: c, cls: [.road, .roadMinor, .roadMain][i])) }
        k.append(Key(rgb: srcRoof[0], cls: .roof)); k.append(Key(rgb: srcRoof[1], cls: .roofSp))
        for (c, f) in srcSide { k.append(Key(rgb: c, cls: f >= 1 ? .sideDark : .sideLit)) }
        k.append(Key(rgb: srcRoute, cls: .route)); k.append(Key(rgb: srcEdge, cls: .routeEdge)); k.append(Key(rgb: srcPassed, cls: .passed))
        return k
    }()

    private static func d2(_ rgb: Int, _ r: Float, _ g: Float, _ b: Float) -> Float {
        let dr = Float((rgb >> 16) & 0xFF) - r, dg = Float((rgb >> 8) & 0xFF) - g, db = Float(rgb & 0xFF) - b
        return dr * dr + dg * dg + db * db
    }

    /// 离哪个源色最近就是哪一类；两源色正中间的过渡像素归 路边(4)/楼边(12)。带缓存。
    private static func classify(_ rgb: Int, cache: inout [Int: Cls]) -> Cls {
        let p = rgb & 0xFFFFFF
        if let c = cache[p] { return c }
        let pr = Float((p >> 16) & 0xFF), pg = Float((p >> 8) & 0xFF), pb = Float(p & 0xFF)
        var a = 0, ad = Float.greatestFiniteMagnitude
        for i in clsKeys.indices {
            let d = d2(clsKeys[i].rgb, pr, pg, pb)
            if d < ad { ad = d; a = i }
        }
        var result = clsKeys[a].cls
        if ad > 3 * 4 * 4 {
            // 找最近的两源色线段投影
            var bi = -1, bj = -1, bd = Float.greatestFiniteMagnitude, bt: Float = 0
            for i in clsKeys.indices {
                for j in (i + 1)..<clsKeys.count {
                    let ar = Float((clsKeys[i].rgb >> 16) & 0xFF), ag = Float((clsKeys[i].rgb >> 8) & 0xFF), ab = Float(clsKeys[i].rgb & 0xFF)
                    let vx = Float((clsKeys[j].rgb >> 16) & 0xFF) - ar
                    let vy = Float((clsKeys[j].rgb >> 8) & 0xFF) - ag
                    let vz = Float(clsKeys[j].rgb & 0xFF) - ab
                    let l2 = vx * vx + vy * vy + vz * vz
                    if l2 == 0 { continue }
                    let t = max(0, min(1, ((pr - ar) * vx + (pg - ag) * vy + (pb - ab) * vz) / l2))
                    let ex = ar + vx * t - pr, ey = ag + vy * t - pg, ez = ab + vz * t - pb
                    let d = ex * ex + ey * ey + ez * ez
                    if d < bd { bd = d; bi = i; bj = j; bt = t }
                }
            }
            if bi >= 0 && bd <= 20 * 20 {
                let ci = clsKeys[bi].cls, cj = clsKeys[bj].cls
                if bt >= 0.25 && bt <= 0.75 {
                    let pair: Set<Cls> = [ci, cj]
                    let roads: [Cls] = [.road, .roadMinor, .roadMain]
                    if pair.contains(.ground) && pair.contains(where: { roads.contains($0) }) { result = .roadEdge }
                    else if pair.contains(.ground) && pair.contains(where: { isBuilding($0) }) { result = .bldEdge }
                }
                if result != .roadEdge && result != .bldEdge { result = bt < 0.5 ? ci : cj }
            }
        }
        cache[p] = result
        return result
    }

    private static func isBuilding(_ c: Cls) -> Bool {
        switch c { case .roof, .roofSp, .sideLit, .sideMid, .sideDark: return true; default: return false }
    }

    // MARK: - 楼块明暗（从高德截图颜色，复用现有 marked 認楼；无需双截图）

    private static func lum(_ c: UInt32) -> Int {
        Int((c >> 16) & 0xFF) * 299 + Int((c >> 8) & 0xFF) * 587 + Int(c & 0xFF) * 114
    }
    /// 高德建筑色：红蓝高、绿低（同 AmapBuildings.marked）
    private static func marked(_ c: UInt32) -> Bool {
        let r = (c >> 16) & 0xFF, g = (c >> 8) & 0xFF, b = c & 0xFF
        return r >= 140 && b >= 140 && g * 2 < min(r, b)
    }
    private static func pinkish(_ c: UInt32) -> Bool { ((c >> 16) & 0xFF) > (c & 0xFF) + 4 }
    /// warpPersp 的「高德未覆盖」哨兵色。r/b 都 255、g=0，会被 marked() 误判成楼，
    /// 而且和路线色 0xFF00FF 撞，必须在分类前单独剔除。
    private static let fog: UInt32 = 0xFFFF00FF

    // MARK: - 编码入口

    /// pixels: 高德斜俯视截图 ARGB（UInt32，0xAARRGGBB），行优先 w×h。
    /// 返回 mapfc fmt2 载荷（44B 头 + raw deflate 的 4bit 分块类别）。
    static func encode(pixels: [UInt32], w: Int, h: Int, meta: Meta) -> Data? {
        guard w > 0, h > 0, pixels.count == w * h, w <= 640, h <= 640, w * h <= 640 * 512 else { return nil }
        let n = w * h
        // 1) 底图逐像素分类（地面/道路/绿地/水/路线…）
        var cache: [Int: Cls] = [:]
        var cls = [UInt8](repeating: 0, count: n)
        var roofLum = [Int](repeating: 0, count: n)
        for i in 0..<n {
            let px = pixels[i]
            if px == fog || (px >> 24) < 200 {          // 雾色 / 透明 → 地面，别进建筑分支
                cls[i] = Cls.ground.rawValue
                roofLum[i] = 0
                continue
            }
            cls[i] = classify(Int(px), cache: &cache).rawValue
            roofLum[i] = lum(px)
        }
        // 2) 楼块：认出的建筑像素，按相对楼顶亮度分 顶/亮墙/中墙/暗墙
        //    0.16.2.169：扩大楼顶基准搜索窗到半径 3（7×7），避免大片背光侧墙中部被误判成楼顶碎点。
        for y in 0..<h {
            let y0 = max(0, y - 3), y1 = min(h - 1, y + 3)
            for x in 0..<w {
                let i = y * w + x
                guard marked(pixels[i]), roofLum[i] > 0 else { continue }   // 雾色 roofLum 已置 0，天然排除
                var peak = roofLum[i]
                let x0 = max(0, x - 3), x1 = min(w - 1, x + 3)
                for ny in y0...y1 {
                    let row = ny * w
                    for nx in x0...x1 {
                        let o = row + nx
                        if marked(pixels[o]), roofLum[o] > 0 {
                            let l = roofLum[o]
                            if l > peak { peak = l }
                        }
                    }
                }
                let roof = max(1, peak)
                let ratio = 1.0 - Float(roofLum[i]) / Float(roof)
                let dark: UInt8 = ratio < 0.04 ? 0 : UInt8(max(0.35, min(1, ratio / 0.15)) * 255)
                let c: Cls
                if dark == 0 { c = pinkish(pixels[i]) ? .roofSp : .roof }
                else if dark < 150 { c = .sideLit }
                else if dark < 215 { c = .sideMid }
                else { c = .sideDark }
                cls[i] = c.rawValue
            }
        }
        // 2.5) 0.16.2.169 去白点两步滤波（根治建筑边缘抗锯齿像素被误分为白色道路导致的雪花白点）：
        //   Pass A：若某道路/路边像素的 8 邻域中有 ≥3 个建筑像素且道路像素 ≤2 个，说明是建筑抗锯齿边，统一改归 bldEdge；
        //   Pass B：3×3 众数去噪，吞并 1px 孤立椒盐杂点，同时提高 deflate 压缩率。
        cleanBuildingEdgesAndDespeckle(&cls, w: w, h: h)
        // 3) 分块 4bit 排布
        let packed = pack4(cls, w: w, h: h)
        // 4) raw deflate
        guard let z = deflateRaw(packed) else { return nil }
        // 5) 44 字节头
        var out = Data(capacity: hdr + z.count)
        func u8(_ v: Int) { out.append(UInt8(v & 0xFF)) }
        func u16(_ v: Int) { u8(v); u8(v >> 8) }
        func i32(_ v: Int32) { u16(Int(v & 0xFFFF)); u16(Int((v >> 16) & 0xFFFF)) }
        u8(hdr); u8(fmtCls4); u16(meta.tok); u16(meta.frame)
        i32(meta.xDm); i32(meta.yDm)
        i32(Int32((meta.lat * 1e7).rounded())); i32(Int32((meta.lon * 1e7).rounded()))
        u16(Int((((meta.bearing.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360) * 10).rounded()) % 3600)
        u16(max(1, min(0xFFFF, meta.mmX))); u16(max(1, min(0xFFFF, meta.mmY))); u16(Int((meta.zoom * 100).rounded()))
        u8(meta.tilt); u8(meta.route ? 1 : 0)
        u16(w); u16(h); u16(meta.au); u16(meta.av)
        u16(16); u16(0)     // ncol=16 类，保留 2 字节
        out.append(z)
        return out
    }

    /// 两步去白点：先将紧贴建筑的伪道路抗锯齿边改归 bldEdge，再做 3×3 孤立像素众数滤波。
    private static func cleanBuildingEdgesAndDespeckle(_ cls: inout [UInt8], w: Int, h: Int) {
        guard w >= 3, h >= 3 else { return }
        let roadMin = Cls.roadMinor.rawValue, roadEd = Cls.roadEdge.rawValue
        let bldMin = Cls.roof.rawValue, bldMax = Cls.sideDark.rawValue
        let bldEd = Cls.bldEdge.rawValue

        // Pass A: 抗锯齿伪白边 → bldEdge
        var passA = cls
        for y in 1..<(h - 1) {
            let row = y * w
            for x in 1..<(w - 1) {
                let i = row + x
                let c = cls[i]
                guard c >= roadMin && c <= roadEd else { continue }
                var bldCnt = 0
                var roadCnt = 0
                for dy in -1...1 {
                    let r = (y + dy) * w
                    for dx in -1...1 {
                        if dx == 0 && dy == 0 { continue }
                        let nc = cls[r + x + dx]
                        if nc >= bldMin && nc <= bldMax { bldCnt += 1 }
                        else if nc >= roadMin && nc <= roadEd { roadCnt += 1 }
                    }
                }
                if bldCnt >= 3 && roadCnt <= 2 {
                    passA[i] = bldEd
                }
            }
        }

        // Pass B: 3×3 孤立点众数去噪（保留路线像素不被吞掉）
        let routeMin = Cls.route.rawValue
        var passB = passA
        var hist = [Int](repeating: 0, count: 16)
        for y in 1..<(h - 1) {
            let row = y * w
            for x in 1..<(w - 1) {
                let i = row + x
                let c = passA[i]
                if c >= routeMin { continue }
                for k in 0..<16 { hist[k] = 0 }
                var same = 0
                for dy in -1...1 {
                    let r = (y + dy) * w
                    for dx in -1...1 {
                        if dx == 0 && dy == 0 { continue }
                        let nc = Int(passA[r + x + dx] & 15)
                        hist[nc] += 1
                        if nc == Int(c) { same += 1 }
                    }
                }
                if same <= 1 {
                    var bestC = Int(c), bestN = 0
                    for k in 0..<16 {
                        if hist[k] > bestN { bestN = hist[k]; bestC = k }
                    }
                    if bestN >= 5 { passB[i] = UInt8(bestC) }
                }
            }
        }
        cls = passB
    }

    /// 16×16 分块顺序；第 k 个像素在 k/2 字节，偶像素低 4 位（同固件 mapfc_tile_off）
    private static func pack4(_ idx: [UInt8], w: Int, h: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: (w * h + 1) / 2)
        for v in 0..<h {
            for u in 0..<w {
                let o = tileOff(w: w, h: h, u: u, v: v)
                let c = idx[v * w + u] & 15
                out[o >> 1] |= UInt8(c << ((o & 1) * 4))
            }
        }
        return out
    }

    private static func tileOff(w: Int, h: Int, u: Int, v: Int) -> Int {
        let ub = u & ~15, vb = v & ~15
        let tw = min(w - ub, 16), bh = min(h - vb, 16)
        return vb * w + ub * bh + (v & 15) * tw + (u & 15)
    }

    /// raw deflate（RFC1951，无 zlib 头）→ 固件 tinfl 直接解。
    /// 与 BadgePacket.zlibForFirmware 的实测一致：`compressed(using: .zlib)` 给出的是裸 deflate 载荷，
    /// 那边是自己手动补 0x78 9C + adler32 才变成 zlib。失败时退回 stored 块（仍是合法 deflate）。
    private static func deflateRaw(_ data: [UInt8]) -> Data? {
        if !data.isEmpty, let d = try? (Data(data) as NSData).compressed(using: .zlib) as Data, !d.isEmpty {
            return d
        }
        return Data(storeBlocks(data))
    }

    /// 不压缩的 deflate stored 块（BTYPE=00），保证任何情况下都能解出来。
    private static func storeBlocks(_ raw: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var offset = 0
        let n = raw.count
        if n == 0 { return [0x01, 0x00, 0x00, 0xFF, 0xFF] }
        while offset < n {
            let chunk = min(65535, n - offset)
            let last = offset + chunk >= n
            out.append(last ? 0x01 : 0x00)
            out.append(UInt8(chunk & 0xFF)); out.append(UInt8((chunk >> 8) & 0xFF))
            out.append(UInt8(~chunk & 0xFF)); out.append(UInt8((~chunk >> 8) & 0xFF))
            out.append(contentsOf: raw[offset..<(offset + chunk)])
            offset += chunk
        }
        return out
    }
}
