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

    static let sideLitMax = 110  // .235 墙面少落最浅sideLit，多sideMid加深轮廓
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
        /// 0.16.2.224：上三分之一带（远景）的楼像素数，覆盖率验收用。
        var topPixels: Int {
            let rows = h / 3
            var c = 0
            for i in 0..<(rows * w) where alpha[i] == 255 { c += 1 }
            return c
        }
    }

    static let bldHard = 6
    private static let bldSoft = 2
    private static let bldMinPx = 12
    private static let bldMinSide = 3
    private static let bldMinFill = 6
    private static let bldMaxShare: Double = 0.6

    /// 楼面明暗分类参数集（0.16.2.223 海外 3D 优化 B1/B2/B3）：
    /// - roofTol：r = 1 − lum/roof 小于此值判屋顶；sideFull：r 达到此值算全暗墙；
    /// - bevel：底边/右侧 2~3px 倒角补墙（保证每栋楼有前侧暗墙 + 右侧亮墙）；
    /// - directional：按像素相对楼块质心的世界方位调 dark（南/东亮、北/西暗，随 bearing 旋转）。
    /// 高德源侧墙反差大，保持 S3-Gate 原标定且不补墙/不做方向光照，避免国内观感回退；
    /// Google 原生 3D 墙面反差小于高德，阈值介于高德与 Apple 之间；Apple 反差最柔，阈值最低。
    struct Shading {
        let roofTol: Float
        let sideFull: Float
        let bevel: Bool
        let directional: Bool
        // 0.16.2.224：掩膜准入按源分开。海外屋顶与地面色差小、远景单栋像素少，
        // 高德标定（差≥6、块≥12px、边≥3px）会把远景小楼整栋丢弃（上半屏无楼主因之一）；
        // Google 放宽到 4/6/2，Apple 浅灰屋顶更柔用 3/6/2（与预检统一，修终检整片过滤）。
        let hard: Int
        let minPx: Int
        let minSide: Int
        let bevelPx: Int   // 0.16.2.226：倒角补墙深度（px），按源 m/px 折算同一物理墙高
        var bevelUpgrade: Bool = false  // .227 Apple：补墙可升级已捕获的浅墙
        static let amap = Shading(roofTol: 0.04, sideFull: 0.15, bevel: false, directional: false, hard: 6, minPx: 12, minSide: 3, bevelPx: 0)
        static let google = Shading(roofTol: 0.012, sideFull: 0.055, bevel: true, directional: true, hard: 3, minPx: 4, minSide: 2, bevelPx: 4, bevelUpgrade: true)  // .235 墙面加深
        // 0.16.2.226 Apple 白楼根因：realistic 屋顶/墙面同为近白、亮度差极小，
        // 绝大多数楼像素落 roof 类（浅青屋顶色）+ 倒角仅 2~3px（Apple 0.70m/px
        // 只折 1.4~2.1m 墙），整栋读成一片白。阈值再压（0.008/0.045）让微弱
        // 墙面明暗进 side 类，倒角加深到 6px（≈4.2m）保证前/右侧墙三阶齐全。
        static let apple = Shading(roofTol: 0.008, sideFull: 0.030, bevel: true, directional: true, hard: 3, minPx: 6, minSide: 2, bevelPx: 6, bevelUpgrade: true)  // .227 离线变体C：side42.7% lit23.8/mid13.8/dark5.1
    }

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

    /// bearing 为截图相机朝向（度，画面上方 = 前进方向），仅 directional 参数集（海外两源）使用。
    static func buildingMask(plain: [UInt32], with: [UInt32], w: Int, h: Int,
                             hardThreshold: Int? = nil,
                             shading: Shading = .amap,
                             bearing: Double = 0) -> BuildingMask? {
        let n = w * h
        guard plain.count == n, with.count == n else { return nil }
        let hardTh = max(2, hardThreshold ?? shading.hard)
        let roofTol = shading.roofTol
        let sideFull = shading.sideFull
        var d = [Int](repeating: 0, count: n)
        var hard = [Bool](repeating: false, count: n)
        var hardCount = 0
        for i in 0..<n {
            let v = chDiff(plain[i], with[i])
            d[i] = v
            if v >= hardTh { hard[i] = true; hardCount += 1 }
        }
        if Double(hardCount) > Double(n) * bldMaxShare {
            // 0.16.2.224：差分超载（Apple realistic vs flat 的地形/标签全图差异等）不再直接判 nil
            // （nil 会让建筑与地面同色、整帧无楼），自适应抬高阈值重算，上限 12。
            if hardTh < 12 {
                return buildingMask(plain: plain, with: with, w: w, h: h,
                                    hardThreshold: hardTh + 3, shading: shading, bearing: bearing)
            }
            return nil
        }

        var alpha = [UInt8](repeating: 0, count: n)
        var dark = [UInt8](repeating: 0, count: n)
        // B3 方向光照因子（仅海外两源分配）：逐像素相对所属楼块质心的方位权重，
        // 在倒角补墙之后统一乘到 dark 上，实测墙与合成倒角墙同享一套朝向明暗。
        var dirFactor: [Float]? = shading.directional ? [Float](repeating: 1, count: n) : nil
        let brgRad = bearing * Double.pi / 180.0
        let sinB = Float(sin(brgRad)), cosB = Float(cos(brgRad))
        var seen = [Bool](repeating: false, count: n)
        var q = [Int](repeating: 0, count: n)
        var count = 0, pixels = 0

        for s in 0..<n {
            if !hard[s] || seen[s] { continue }
            var head = 0, tail = 0
            q[tail] = s; tail += 1; seen[s] = true
            var x0 = s % w, x1 = x0, y0 = s / w, y1 = y0
            var sumX = 0, sumY = 0
            while head < tail {
                let p = q[head]; head += 1
                let x = p % w, y = p / w
                sumX += x; sumY += y
                if x < x0 { x0 = x }; if x > x1 { x1 = x }
                if y < y0 { y0 = y }; if y > y1 { y1 = y }
                if x > 0 && hard[p - 1] && !seen[p - 1] { seen[p - 1] = true; q[tail] = p - 1; tail += 1 }
                if x + 1 < w && hard[p + 1] && !seen[p + 1] { seen[p + 1] = true; q[tail] = p + 1; tail += 1 }
                if y > 0 && hard[p - w] && !seen[p - w] { seen[p - w] = true; q[tail] = p - w; tail += 1 }
                if y + 1 < h && hard[p + w] && !seen[p + w] { seen[p + w] = true; q[tail] = p + w; tail += 1 }
            }
            let bw = x1 - x0 + 1, bh = y1 - y0 + 1
            if tail < shading.minPx || bw < shading.minSide || bh < shading.minSide || tail * bldMinFill < bw * bh { continue }
            var ls = [Int](repeating: 0, count: tail)
            for k in 0..<tail { ls[k] = lum(with[q[k]]) }
            ls.sort()
            let roof = max(1, ls[min(tail - 1, tail * 9 / 10)])
            // B3：质心 + 归一化半径（包围盒半长边，下限 4px 防小楼权重爆表）
            let cxF = Float(sumX) / Float(tail), cyF = Float(sumY) / Float(tail)
            let radius = max(4.0, Float(max(bw, bh)) * 0.5)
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
                if dirFactor != nil {
                    // 屏幕偏移 (dx 右, dy 下) → 世界 (东, 北)：画面上方 = bearing 前进方向。
                    // 右向量 = (cosB, −sinB)，前向量 = (sinB, cosB)，dy 向下即 −前向。
                    let dx = Float(p % w) - cxF, dy = Float(p / w) - cyF
                    let east = dx * cosB - dy * sinB
                    let north = -dx * sinB - dy * cosB
                    // 东南亮、西北暗：s = (东 − 北)/(√2·radius) ∈ [−1, 1]，
                    // dark 乘 (1 − 0.30·s)：东南侧最亮 ×0.70、西北侧最暗 ×1.30。
                    let s = max(-1.0, min(1.0, (east - north) / (1.4142 * radius)))
                    dirFactor?[p] = 1.0 - 0.30 * s
                }
            }
            count += 1; pixels += tail
        }

        // B2：海外两源（Google/Apple）原生 3D 侧墙反差都比高德柔，低层密集区单栋像素少、
        // 侧墙容易被分类吞掉：对楼块底边/右侧边缘补齐 2~3px 立体倒角，
        // 让每栋海外楼在样式 16/17/18 下都呈现与国内高德 M04 一致的屋顶 + 立体侧墙层次。
        if shading.bevel && count > 0 {
            let bp = max(2, shading.bevelPx)
            for y in 0..<h {
                let row = y * w
                for x in 0..<w {
                    let p = row + x
                    guard alpha[p] == 255, dark[p] == 0 || shading.bevelUpgrade else { continue }
                    // 到楼块底边的距离（向下 bp+1 内找非楼像素）
                    var belowDist = bp + 1
                    for d in 1...(bp + 1) {
                        if y + d >= h || alpha[p + d * w] == 0 { belowDist = d; break }
                    }
                    if belowDist <= 2 {
                        dark[p] = max(dark[p], shading.bevelUpgrade ? 240 : 220)   // 前侧阴影墙（sideDark）
                    } else if belowDist <= bp {
                        dark[p] = max(dark[p], shading.bevelUpgrade ? 180 : 155)   // 过渡侧墙（sideMid）
                    } else {
                        var rightDist = bp + 1
                        for d in 1...(bp + 1) {
                            if x + d >= w || alpha[p + d] == 0 { rightDist = d; break }
                        }
                        if rightDist <= max(2, bp - 2) {
                            dark[p] = max(dark[p], 105) // 右侧受光墙（sideLit）
                        }
                    }
                }
            }
        }

        // B3 落地：方向因子统一乘到所有墙面像素（实测墙 + 倒角补墙），屋顶 dark=0 不受影响；
        // 下限 40 保证最亮侧墙仍是 sideLit 而不塌回屋顶，上限 255 截断。
        // 性能：530² 一趟线性扫描，与既有倒角/软边缘同级；国内路径 dirFactor 为 nil 直接跳过。
        if let dirFactor, count > 0 {
            for p in 0..<n where dark[p] > 0 {
                let v = Float(dark[p]) * dirFactor[p]
                dark[p] = UInt8(max(40.0, min(255.0, v.rounded())))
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
                          hardThreshold: Int? = nil,
                          baseKind: BaseKind = .amap) -> (data: Data, bldCount: Int, ncol: Int, bldPixels: Int, topPixels: Int, diffPixels: Int, maskNil: Bool)? {
        guard w > 0, h > 0, w <= 640, h <= 640, w * h <= 640 * 512 else { return nil }
        let n = w * h
        guard plain.count == n, withBuildings.count == n else { return nil }

        // 1) S3-Gate A7 双截图楼块掩膜（纯亮度差分；0.16.2.223 起按源选 Shading 参数集：
        //    高德原标定 / Google 0.02·0.08+倒角+方向光照 / Apple 0.015·0.065+倒角+方向光照）
        let shading: Shading
        switch baseKind {
        case .amap: shading = .amap
        case .googleSemantic: shading = .google
        case .apple: shading = .apple
        }
        // 0.16.2.229 原因码差分统计：diffPixels = 逐像素色差 ≥ hard 阈值的像素数，
        // 区分 NO_BLD（差分=0，plain/with 无楼差）与 MASK_NIL（差分>0 但掩膜 nil）。
        let hardTh = max(2, hardThreshold ?? shading.hard)
        var diffPixels = 0
        for i in 0..<n where chDiff(plain[i], withBuildings[i]) >= hardTh { diffPixels += 1 }
        let mask = buildingMask(plain: plain, with: withBuildings, w: w, h: h,
                                hardThreshold: hardThreshold, shading: shading,
                                bearing: meta.bearing)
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
        return (out, mask?.count ?? 0, mt.table.count, mask?.pixels ?? 0, mask?.topPixels ?? 0,
                diffPixels, mask == nil)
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
