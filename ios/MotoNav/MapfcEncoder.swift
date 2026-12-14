import Foundation

/// 完整 1:1 移植自 PathGao/S3-Gate `FullColor.kt`（A7 双截图楼块掩膜 + FMT_MIX8_DEFLATE fmt 3 混色抗锯齿）：
/// - `Buildings.mask(plain, with)`：同一相机位置关楼/开楼两张高德截图逐像素差分，4 邻接连通块去噪 +
///   90 百分位楼顶亮度标定，把楼顶 / 亮墙 / 中墙 / 暗墙 / 半透明楼边精确分离（彻底告别颜色猜楼与白点）
/// - `ClassifyMix` + `paintMix` + `mixTable`：保留高德全部抗锯齿边缘（≤256 种两类混色表 + 8bit 16×16 分块 + raw deflate）
/// - 固件侧按 S3-Gate M04（夜）/ M05（昼）16 色查色表实时展开成 256 色 RGB565 调色板
enum MapfcEncoder {
    static let bulkType = 14
    static let hdr = 44
    static let fmtCls4 = 2
    static let fmtMix8 = 3
    static let tile = 16

    // 语义类别（与 S3-Gate FullColor.Cls / 固件 mapfc.h MAPFC_C_* 严格一致）
    enum Cls: UInt8 {
        case ground = 0, roadMinor, road, roadMain, roadEdge, green, water
        case roof, roofSp, sideLit, sideMid, sideDark, bldEdge, route, routeEdge, passed
    }

    // S3-Gate FullColor.Src 高德源色（RGB888）
    static let srcBlock  = 0xEBF3FA
    static let srcRoads  = [0xC4D2DC, 0xD0DFE8, 0xC2D0D9]
    static let srcGreen  = 0xAAED95
    static let srcWater  = 0x82DCFA
    static let srcRoof   = [0xDAE5EE, 0xEEDEE5]
    static let srcSide: [(Int, Float)] = [(0xCCD6DE, 0.5), (0xBAC3CA, 1.0), (0xDECFD6, 0.5)]
    static let srcRoute  = 0xFF00FF
    static let srcEdge   = 0x0000FF
    static let srcPassed = 0xFF0000

    static let sideLitMax = 160
    static let sideMidMax = 224

    struct Meta {
        var tok: Int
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

    // MARK: - S3-Gate FullColor.Buildings（A7 双截图楼块掩膜）

    struct BuildingMask {
        let w: Int, h: Int
        let alpha: [UInt8]
        let dark: [UInt8]
        let count: Int
        let pixels: Int
    }

    static let bldHard = 6
    private static let bldSoft = 2
    private static let bldMinPx = 12
    private static let bldMinSide = 3
    private static let bldMinFill = 6
    private static let bldRoofTol: Float = 0.04
    private static let bldSideFull: Float = 0.15
    private static let bldMaxShare: Double = 0.6

    private static func lum(_ c: UInt32) -> Int {
        Int((c >> 16) & 0xFF) * 299 + Int((c >> 8) & 0xFF) * 587 + Int(c & 0xFF) * 114
    }

    private static func chDiff(_ a: UInt32, _ b: UInt32) -> Int {
        let dr = abs(Int((a >> 16) & 0xFF) - Int((b >> 16) & 0xFF))
        let dg = abs(Int((a >> 8) & 0xFF) - Int((b >> 8) & 0xFF))
        let db = abs(Int(a & 0xFF) - Int(b & 0xFF))
        return max(dr, max(dg, db))
    }

    private static func pinkish(_ c: UInt32) -> Bool {
        Int((c >> 16) & 0xFF) > Int(c & 0xFF) + 4
    }

    static func buildingMask(plain: [UInt32], with: [UInt32], w: Int, h: Int,
                             hardThreshold: Int = bldHard,
                             appleShading: Bool = false) -> BuildingMask? {
        let n = w * h
        guard plain.count == n, with.count == n else { return nil }
        let hardTh = max(2, hardThreshold)
        let roofTol: Float = appleShading ? 0.015 : bldRoofTol
        let sideFull: Float = appleShading ? 0.065 : bldSideFull
        var d = [Int](repeating: 0, count: n)
        var hard = [Bool](repeating: false, count: n)
        var hardCount = 0
        for i in 0..<n {
            let v = chDiff(plain[i], with[i])
            d[i] = v
            if v >= hardTh { hard[i] = true; hardCount += 1 }
        }
        if Double(hardCount) > Double(n) * bldMaxShare { return nil }

        var alpha = [UInt8](repeating: 0, count: n)
        var dark = [UInt8](repeating: 0, count: n)
        var seen = [Bool](repeating: false, count: n)
        var q = [Int](repeating: 0, count: n)
        var count = 0, pixels = 0

        for s in 0..<n {
            if !hard[s] || seen[s] { continue }
            var head = 0, tail = 0
            q[tail] = s; tail += 1; seen[s] = true
            var x0 = s % w, x1 = x0, y0 = s / w, y1 = y0
            while head < tail {
                let p = q[head]; head += 1
                let x = p % w, y = p / w
                if x < x0 { x0 = x }; if x > x1 { x1 = x }
                if y < y0 { y0 = y }; if y > y1 { y1 = y }
                if x > 0 && hard[p - 1] && !seen[p - 1] { seen[p - 1] = true; q[tail] = p - 1; tail += 1 }
                if x + 1 < w && hard[p + 1] && !seen[p + 1] { seen[p + 1] = true; q[tail] = p + 1; tail += 1 }
                if y > 0 && hard[p - w] && !seen[p - w] { seen[p - w] = true; q[tail] = p - w; tail += 1 }
                if y + 1 < h && hard[p + w] && !seen[p + w] { seen[p + w] = true; q[tail] = p + w; tail += 1 }
            }
            let bw = x1 - x0 + 1, bh = y1 - y0 + 1
            if tail < bldMinPx || bw < bldMinSide || bh < bldMinSide || tail * bldMinFill < bw * bh { continue }
            var ls = [Int](repeating: 0, count: tail)
            for k in 0..<tail { ls[k] = lum(with[q[k]]) }
            ls.sort()
            let roof = max(1, ls[min(tail - 1, tail * 9 / 10)])
            for k in 0..<tail {
                let p = q[k]
                let r = 1.0 - Float(lum(with[p])) / Float(roof)
                alpha[p] = 255
                if r < roofTol {
                    dark[p] = 0
                } else {
                    let frac = max(0.35, min(1.0, r / sideFull))
                    dark[p] = UInt8((frac * 255.0).rounded())
                }
            }
            count += 1; pixels += tail
        }

        // Apple Maps 浅色 3D 建筑本身侧墙反差较柔：对楼块底边/右侧边缘补齐立体倒角，
        // 让每栋海外楼在样式 16/17/18 下都呈现与国内高德 M04 一致的「冰蓝屋顶 + 深海蓝立体侧墙」层次。
        if appleShading && count > 0 {
            for y in 0..<h {
                let row = y * w
                for x in 0..<w {
                    let p = row + x
                    guard alpha[p] == 255, dark[p] == 0 else { continue }
                    let below1 = (y + 1 < h) ? alpha[p + w] : 0
                    let below2 = (y + 2 < h) ? alpha[p + 2 * w] : 0
                    let below3 = (y + 3 < h) ? alpha[p + 3 * w] : 0
                    if below1 == 0 || below2 == 0 {
                        dark[p] = 220   // 前侧阴影墙（sideDark）
                    } else if below3 == 0 {
                        dark[p] = 155   // 过渡侧墙（sideMid）
                    } else {
                        let right1 = (x + 1 < w) ? alpha[p + 1] : 0
                        let right2 = (x + 2 < w) ? alpha[p + 2] : 0
                        if right1 == 0 || right2 == 0 {
                            dark[p] = 105 // 右侧受光墙（sideLit）
                        }
                    }
                }
            }
        }

        // 软边缘过渡像素：挨着楼且差值 ≥ SOFT，按差值半透明混
        for y in 0..<h {
            for x in 0..<w {
                let p = y * w + x
                if alpha[p] != 0 || d[p] < bldSoft { continue }
                var nb = -1
                for dy in -1...1 {
                    let yy = y + dy
                    if yy < 0 || yy >= h { continue }
                    for dx in -1...1 {
                        let xx = x + dx
                        if xx < 0 || xx >= w { continue }
                        let o = yy * w + xx
                        if alpha[o] == 255 { nb = o }
                    }
                }
                if nb < 0 { continue }
                let aVal = max(1, min(254, d[p] * 255 / (2 * hardTh)))
                alpha[p] = UInt8(aVal)
                dark[p] = dark[nb]
            }
        }
        return BuildingMask(w: w, h: h, alpha: alpha, dark: dark, count: count, pixels: pixels)
    }

    // MARK: - S3-Gate FullColor.Mix + ClassifyMix + paintMix + mixTable（fmt 3）

    private static let mixQ = 4
    private static func mixPure(_ c: Int) -> Int { c | (c << 4) }
    private static func mixOf(_ a: Int, _ b: Int, _ q: Int) -> Int {
        if a == b || q <= 0 { return mixPure(a) }
        if q >= mixQ { return mixPure(b) }
        return a < b ? (a | (b << 4) | (q << 8)) : (b | (a << 4) | ((mixQ - q) << 8))
    }
    private static func mixA(_ m: Int) -> Int { m & 15 }
    private static func mixB(_ m: Int) -> Int { (m >> 4) & 15 }
    private static func mixQVal(_ m: Int) -> Int { m >> 8 }
    private static func mixMain(_ m: Int) -> Int { mixQVal(m) * 2 <= mixQ ? mixA(m) : mixB(m) }

    private struct Key { let rgb: Int; let cls: Int }
    private static let allKeys: [Key] = {
        var k: [Key] = [
            Key(rgb: srcBlock, cls: Int(Cls.ground.rawValue)),
            Key(rgb: srcGreen, cls: Int(Cls.green.rawValue)),
            Key(rgb: srcWater, cls: Int(Cls.water.rawValue))
        ]
        let roadCls = [Int(Cls.road.rawValue), Int(Cls.roadMinor.rawValue), Int(Cls.roadMain.rawValue)]
        for (i, c) in srcRoads.enumerated() { k.append(Key(rgb: c, cls: roadCls[i])) }
        k.append(Key(rgb: srcRoof[0], cls: Int(Cls.roof.rawValue)))
        k.append(Key(rgb: srcRoof[1], cls: Int(Cls.roofSp.rawValue)))
        for (c, f) in srcSide {
            k.append(Key(rgb: c, cls: Int(f >= 1 ? Cls.sideDark.rawValue : Cls.sideLit.rawValue)))
        }
        k.append(Key(rgb: srcRoute, cls: Int(Cls.route.rawValue)))
        k.append(Key(rgb: srcEdge, cls: Int(Cls.routeEdge.rawValue)))
        k.append(Key(rgb: srcPassed, cls: Int(Cls.passed.rawValue)))
        return k
    }()

    private static let plainKeys: [Key] = allKeys.filter {
        let c = $0.cls
        return !(c >= Int(Cls.roof.rawValue) && c <= Int(Cls.sideDark.rawValue))
    }

    private static func classifyMixPixel(_ rgb: Int, keys: [Key], cache: inout [Int: Int]) -> Int {
        let p = rgb & 0xFFFFFF
        if let hit = cache[p] { return hit }
        let pr = Float((p >> 16) & 0xFF), pg = Float((p >> 8) & 0xFF), pb = Float(p & 0xFF)
        var a = 0, ad = Float.greatestFiniteMagnitude
        for i in keys.indices {
            let c = keys[i].rgb
            let dr = Float((c >> 16) & 0xFF) - pr
            let dg = Float((c >> 8) & 0xFF) - pg
            let db = Float(c & 0xFF) - pb
            let d = dr * dr + dg * dg + db * db
            if d < ad { ad = d; a = i }
        }
        let result: Int
        if ad <= 3.0 * 2.0 * 2.0 {
            result = mixPure(keys[a].cls)
        } else {
            var bi = -1, bj = -1, bd = Float.greatestFiniteMagnitude, bt: Float = 0
            for i in keys.indices {
                let ci = keys[i].rgb
                let ar = Float((ci >> 16) & 0xFF), ag = Float((ci >> 8) & 0xFF), ab = Float(ci & 0xFF)
                for j in (i + 1)..<keys.count {
                    let cj = keys[j].rgb
                    let vx = Float((cj >> 16) & 0xFF) - ar
                    let vy = Float((cj >> 8) & 0xFF) - ag
                    let vz = Float(cj & 0xFF) - ab
                    let l2 = vx * vx + vy * vy + vz * vz
                    if l2 == 0 { continue }
                    let t = max(0, min(1, ((pr - ar) * vx + (pg - ag) * vy + (pb - ab) * vz) / l2))
                    let ex = ar + vx * t - pr, ey = ag + vy * t - pg, ez = ab + vz * t - pb
                    let d = ex * ex + ey * ey + ez * ez
                    if d < bd { bd = d; bi = i; bj = j; bt = t }
                }
            }
            if bi >= 0 && bd <= 20.0 * 20.0 {
                result = mixOf(keys[bi].cls, keys[bj].cls, Int((bt * Float(mixQ)).rounded()))
            } else {
                result = mixPure(keys[a].cls)
            }
        }
        cache[p] = result
        return result
    }

    private static func buildMixTable(_ mix: [Int]) -> (table: [UInt16], idx: [UInt8]) {
        var levels = mixQ
        let n = mix.count
        var keyOf = [Int](repeating: 0, count: n)
        while true {
            var code = [Int: Int](minimumCapacity: 256)
            for i in 0..<n {
                let m = mix[i]
                let q = (mixQVal(m) * levels + mixQ / 2) / mixQ
                let k = mixOf(mixA(m), mixB(m), q * mixQ / levels)
                keyOf[i] = k
                if code[k] == nil { code[k] = code.count }
            }
            if code.count <= 256 || levels == 1 {
                var table = [UInt16](repeating: 0, count: code.count)
                for (k, i) in code {
                    let low = mixA(k) | (mixB(k) << 4)
                    let high = min(255, mixQVal(k) * 256 / mixQ)
                    table[i] = UInt16(low | (high << 8))
                }
                var idx = [UInt8](repeating: 0, count: n)
                for i in 0..<n { idx[i] = UInt8(code[keyOf[i]] ?? 0) }
                return (table, idx)
            }
            levels /= 2
        }
    }

    // MARK: - 完整 S3-Gate M04 编码入口（fmt 3：FMT_MIX8_DEFLATE）

    enum BaseKind {
        case amap
        case googleSemantic
        case apple
    }

    static func encodeM04(plain: [UInt32], withBuildings: [UInt32], w: Int, h: Int, meta: Meta,
                          hardThreshold: Int = bldHard,
                          baseKind: BaseKind = .amap) -> (data: Data, bldCount: Int, ncol: Int)? {
        guard w > 0, h > 0, w <= 640, h <= 640, w * h <= 640 * 512 else { return nil }
        let n = w * h
        guard plain.count == n, withBuildings.count == n else { return nil }

        // 1) S3-Gate A7 双截图楼块掩膜（纯亮度差分；Google 原生 3D 与高德同构，仅 Apple 需柔和侧墙增强）
        let mask = buildingMask(plain: plain, with: withBuildings, w: w, h: h,
                                hardThreshold: hardThreshold, appleShading: baseKind == .apple)
        let basePixels = mask != nil ? plain : withBuildings

        // 2) 底图语义分类
        let baseRaw: [UInt8]
        switch baseKind {
        case .amap:
            baseRaw = MapGeo.classifyAmapBase(basePixels, w: w, h: h)
        case .googleSemantic:
            baseRaw = GmsCaptureHost.classifyGoogleSemanticBase(basePixels, w: w, h: h)
        case .apple:
            baseRaw = OverseasRaster.classifyAppleForM04(basePixels, w: w, h: h)
        }
        var baseCls = [Int](repeating: Int(Cls.ground.rawValue), count: n)
        for i in 0..<n {
            if (basePixels[i] >> 24) < 200 {
                baseCls[i] = Int(Cls.ground.rawValue)
                continue
            }
            switch baseRaw[i] {
            case MapGeo.PX_ROAD:  baseCls[i] = Int(Cls.road.rawValue)
            case MapGeo.PX_PARK:  baseCls[i] = Int(Cls.green.rawValue)
            case MapGeo.PX_WATER: baseCls[i] = Int(Cls.water.rawValue)
            default:              baseCls[i] = Int(Cls.ground.rawValue)
            }
        }
        var mix = [Int](repeating: 0, count: n)
        for y in 0..<h {
            let row = y * w
            for x in 0..<w {
                let i = row + x
                let c = baseCls[i]
                // 0.16.2.179：白色路网（PX_ROAD→roadMinor/road/roadMain）走纯色，不参与 4 邻域软混色，
                // 否则细白线被揉成灰边发虚；roadEdge 仍是边缘过渡类，保留混色。
                let isRoadBody = (c == Cls.roadMinor.rawValue || c == Cls.road.rawValue || c == Cls.roadMain.rawValue)
                var diffCls = -1, diffCnt = 0
                if x > 0 { let o = baseCls[i - 1]; if o != c { diffCls = o; diffCnt += 1 } }
                if x + 1 < w { let o = baseCls[i + 1]; if o != c { diffCls = o; diffCnt += 1 } }
                if y > 0 { let o = baseCls[i - w]; if o != c { diffCls = o; diffCnt += 1 } }
                if y + 1 < h { let o = baseCls[i + w]; if o != c { diffCls = o; diffCnt += 1 } }
                if !isRoadBody && diffCls >= 0 && diffCnt > 0 {
                    // 按 4 邻域异类数量柔和抗锯齿（25% / 50%）
                    mix[i] = mixOf(c, diffCls, min(mixQ / 2, diffCnt))
                } else {
                    mix[i] = mixPure(c)
                }
            }
        }

        // 3) paintMix（把 A7 掩膜的楼顶/三阶侧墙/半透明抗锯齿楼边画进混色数组）
        if let m = mask {
            for i in 0..<n {
                let a = Int(m.alpha[i])
                if a == 0 { continue }
                let dk = Int(m.dark[i])
                let c: Int
                if dk == 0 {
                    c = Int((pinkish(withBuildings[i]) ? Cls.roofSp : Cls.roof).rawValue)
                } else if dk < sideLitMax {
                    c = Int(Cls.sideLit.rawValue)
                } else if dk < sideMidMax {
                    c = Int(Cls.sideMid.rawValue)
                } else {
                    c = Int(Cls.sideDark.rawValue)
                }
                mix[i] = mixOf(mixMain(mix[i]), c, (a * mixQ + 127) / 255)
            }
        }

        // 4) 构建 ≤256 条混色表 + 16×16 分块 8bit + raw deflate
        let mt = buildMixTable(mix)
        let packed = pack8(mt.idx, w: w, h: h)
        guard let z = deflateRaw(packed) else { return nil }

        // 5) 44B 头 + 2*ncol 混色表 + raw deflate
        var out = Data(capacity: hdr + mt.table.count * 2 + z.count)
        func u8(_ v: Int) { out.append(UInt8(v & 0xFF)) }
        func u16(_ v: Int) { u8(v); u8(v >> 8) }
        func i32(_ v: Int32) { u16(Int(v & 0xFFFF)); u16(Int((v >> 16) & 0xFFFF)) }
        u8(hdr); u8(fmtMix8); u16(meta.tok); u16(meta.frame)
        i32(meta.xDm); i32(meta.yDm)
        i32(Int32((meta.lat * 1e7).rounded())); i32(Int32((meta.lon * 1e7).rounded()))
        u16(Int((((meta.bearing.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360) * 10).rounded()) % 3600)
        u16(max(1, min(0xFFFF, meta.mmX))); u16(max(1, min(0xFFFF, meta.mmY))); u16(Int((meta.zoom * 100).rounded()))
        u8(meta.tilt); u8(meta.route ? 1 : 0)
        u16(w); u16(h); u16(meta.au); u16(meta.av)
        u16(mt.table.count); u16(0)
        for entry in mt.table { u16(Int(entry)) }
        out.append(z)
        return (out, mask?.count ?? 0, mt.table.count)
    }

    /// 16×16 分块 8bit 布局（同 S3-Gate FullColor.pack8 / 固件 mapfc_tile_off）
    private static func pack8(_ idx: [UInt8], w: Int, h: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: w * h)
        for v in 0..<h {
            let row = v * w
            for u in 0..<w {
                out[tileOff(w: w, h: h, u: u, v: v)] = idx[row + u]
            }
        }
        return out
    }

    private static func tileOff(w: Int, h: Int, u: Int, v: Int) -> Int {
        let ub = u & ~15, vb = v & ~15
        let tw = min(w - ub, 16), bh = min(h - vb, 16)
        return vb * w + ub * bh + (v & 15) * tw + (u & 15)
    }

    private static func deflateRaw(_ data: [UInt8]) -> Data? {
        if !data.isEmpty, let d = try? (Data(data) as NSData).compressed(using: .zlib) as Data, !d.isEmpty {
            return d
        }
        return Data(storeBlocks(data))
    }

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
