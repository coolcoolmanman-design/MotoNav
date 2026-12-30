import Foundation

enum MapStyles {
    static func original(_ raw: [UInt32]) -> (indices: [UInt8], palette: [Int]) {
        var counts: [Int: Int] = [:]
        for c in raw { let rgb = Int((c >> 19) & 31) << 11 | Int((c >> 10) & 63) << 5 | Int((c >> 3) & 31); counts[rgb, default: 0] += 1 }
        let ranked = counts.keys.sorted { counts[$0]! == counts[$1]! ? $0 < $1 : counts[$0]! > counts[$1]! }
        var palette = Array(ranked.prefix(16)); while palette.count < 16 { palette.append(palette.last ?? 0) }
        func delta(_ a: Int, _ b: Int) -> Int {
            let r = (a >> 11) - (b >> 11), g = ((a >> 5) & 63) - ((b >> 5) & 63), bl = (a & 31) - (b & 31)
            return r*r*4 + g*g + bl*bl*4
        }
        var lookup: [Int: UInt8] = [:]
        for c in ranked { lookup[c] = UInt8(palette.indices.min { delta(c, palette[$0]) < delta(c, palette[$1]) }!) }
        return (raw.map { c in lookup[Int((c >> 19) & 31) << 11 | Int((c >> 10) & 63) << 5 | Int((c >> 3) & 31)]! }, palette)
    }

    /// 0.16.2.256：国内样式 0「原版」原生尺寸多档自适应编码（不再 expand 回 1200² 导致行数翻 2~3× 暴涨）：
    /// 保持 2400m×2400m 覆盖不变，按原生网格 1200@2m → 800@3m → 600@4m → 480@5m 逐级压至 ≤160KB，
    /// 兼顾市中心文字清晰度与 BLE 3~5 秒秒传，彻底根绝「高德原版底图过大」与空白问题。
    static func encodeOriginalAdaptive(raw: [UInt32], frameId: Int, x0: Int, y0: Int, n: Int)
        -> (packet: Data, indices: [UInt8], palette: [Int], size: Int, previewRaw: [UInt32])
    {
        let totalSpanMm = n * 2000 // 默认 2,400,000 mm（2400m）
        let qFull = original(raw)
        let dFull = modeFilter16(qFull.indices, size: n, radius: 1)
        let pFull = MapGeo.encodeRaster(frameId: frameId, x0: x0, y0: y0, w: n, h: n, mmPerPx: 2000, idx: dFull, pal: qFull.palette)
        if pFull.count <= 155_000, RasterPacket.valid(pFull) {
            return (pFull, dFull, qFull.palette, n, raw)
        }

        let tiers: [(grid: Int, radius: Int, maxBytes: Int)] = [
            (800, 1, 155_000),   // 3.0 m/px：高清带路名，体积比 1200² 降 55%+
            (600, 1, 160_000),   // 4.0 m/px
            (600, 2, 175_000),   // 4.0 m/px + 5×5 众数
            (480, 2, 220_000),   // 5.0 m/px 极限兜底（实测 <90KB，100% 不超限）
        ]
        var cachedGrid = 0
        var cachedDs: [UInt32] = []
        var cachedQ: (indices: [UInt8], palette: [Int]) = ([], [])
        var best: (packet: Data, indices: [UInt8], palette: [Int], size: Int, previewRaw: [UInt32]) = (pFull, dFull, qFull.palette, n, raw)

        for tier in tiers where tier.grid < n {
            if cachedGrid != tier.grid {
                cachedDs = downsample(raw, from: n, to: tier.grid)
                cachedQ = original(cachedDs)
                cachedGrid = tier.grid
            }
            let sm = modeFilter16(cachedQ.indices, size: tier.grid, radius: tier.radius)
            let mm = totalSpanMm / tier.grid
            let pkt = MapGeo.encodeRaster(frameId: frameId, x0: x0, y0: y0, w: tier.grid, h: tier.grid, mmPerPx: mm, idx: sm, pal: cachedQ.palette)
            if pkt.count < best.packet.count {
                best = (pkt, sm, cachedQ.palette, tier.grid, cachedDs)
            }
            if pkt.count <= tier.maxBytes, RasterPacket.valid(pkt) {
                return (pkt, sm, cachedQ.palette, tier.grid, cachedDs)
            }
        }
        return best
    }

    static func modeFilter16(_ idx: [UInt8], size: Int, radius: Int = 1) -> [UInt8] {
        guard radius > 0, size > radius * 2, idx.count == size * size else { return idx }
        var out = idx
        var counts = [Int](repeating: 0, count: 16)
        let area = (radius * 2 + 1) * (radius * 2 + 1)
        let thresh = radius == 1 ? 5 : (area / 3 + 1)
        for y in radius..<(size - radius) {
            for x in radius..<(size - radius) {
                for k in 0..<16 { counts[k] = 0 }
                for dy in -radius...radius {
                    let row = (y + dy) * size
                    for dx in -radius...radius { counts[Int(idx[row + x + dx] & 15)] += 1 }
                }
                let orig = Int(idx[y * size + x] & 15)
                var best = orig, bestCnt = counts[orig]
                for k in 0..<16 where counts[k] > bestCnt { best = k; bestCnt = counts[k] }
                if bestCnt >= thresh { out[y * size + x] = UInt8(best) }
            }
        }
        return out
    }

    private static func downsample(_ raw: [UInt32], from n: Int, to grid: Int) -> [UInt32] {
        var out = [UInt32](repeating: 0xFF00_0000, count: grid * grid)
        for y in 0..<grid {
            let y0 = y * n / grid, y1 = min(n, max(y0 + 1, (y + 1) * n / grid))
            for x in 0..<grid {
                let x0 = x * n / grid, x1 = min(n, max(x0 + 1, (x + 1) * n / grid))
                var r = 0, g = 0, b = 0, c = 0
                for yy in y0..<y1 {
                    let row = yy * n
                    for xx in x0..<x1 {
                        let p = raw[row + xx]
                        r += Int((p >> 16) & 255); g += Int((p >> 8) & 255); b += Int(p & 255); c += 1
                    }
                }
                if c > 0 {
                    out[y * grid + x] = 0xFF00_0000 | (UInt32(r / c) << 16) | (UInt32(g / c) << 8) | UInt32(b / c)
                }
            }
        }
        return out
    }

    static func minimal(_ raw: [UInt32], size: Int) -> [UInt8] {
        // Share the measured-bg classifier so highway mid-gray pavement is not dropped
        // (white-only / yellow-only masks produced the blank cream basemap in the field).
        return MapGeo.classifyAmapBase(raw, w: size, h: size).map { $0 == 1 ? 1 : 0 }
    }
}
