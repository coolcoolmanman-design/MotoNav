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

    /// 0.16.2.248：国内样式 0「原版」自适应压缩编码（先 1200² 轻度 3×3 众数去噪；超 320 KB 自动降采样至 600² / 400² 再展开，
    /// 彻底根除「高德原版底图过大」无法显示的报错）。
    static func encodeOriginalAdaptive(raw: [UInt32], frameId: Int, x0: Int, y0: Int, n: Int) -> (packet: Data, indices: [UInt8], palette: [Int]) {
        let qFull = original(raw)
        let denoised = modeFilter16(qFull.indices, size: n)
        let pFull = MapGeo.encodeRaster(frameId: frameId, x0: x0, y0: y0, w: n, h: n, mmPerPx: 2000, idx: denoised, pal: qFull.palette)
        if pFull.count <= 320_000, RasterPacket.valid(pFull) {
            return (pFull, denoised, qFull.palette)
        }
        for grid in [600, 400] {
            let ds = downsample(raw, from: n, to: grid)
            let q = original(ds)
            let sm = modeFilter16(q.indices, size: grid)
            let exp = expand(sm, from: grid, to: n)
            let pkt = MapGeo.encodeRaster(frameId: frameId, x0: x0, y0: y0, w: n, h: n, mmPerPx: 2000, idx: exp, pal: q.palette)
            if pkt.count <= 460_000, RasterPacket.valid(pkt) {
                return (pkt, exp, q.palette)
            }
        }
        return (pFull, denoised, qFull.palette)
    }

    static func modeFilter16(_ idx: [UInt8], size: Int) -> [UInt8] {
        guard size > 2, idx.count == size * size else { return idx }
        var out = idx
        var counts = [Int](repeating: 0, count: 16)
        for y in 1..<(size - 1) {
            for x in 1..<(size - 1) {
                for k in 0..<16 { counts[k] = 0 }
                for dy in -1...1 {
                    let row = (y + dy) * size
                    for dx in -1...1 { counts[Int(idx[row + x + dx] & 15)] += 1 }
                }
                let orig = Int(idx[y * size + x] & 15)
                var best = orig, bestCnt = counts[orig]
                for k in 0..<16 where counts[k] > bestCnt { best = k; bestCnt = counts[k] }
                if bestCnt >= 5 { out[y * size + x] = UInt8(best) }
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

    private static func expand(_ idx: [UInt8], from grid: Int, to n: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: n * n)
        for y in 0..<n {
            let sr = min(grid - 1, y * grid / n) * grid
            let dr = y * n
            for x in 0..<n { out[dr + x] = idx[sr + min(grid - 1, x * grid / n)] }
        }
        return out
    }

    static func minimal(_ raw: [UInt32], size: Int) -> [UInt8] {
        // Share the measured-bg classifier so highway mid-gray pavement is not dropped
        // (white-only / yellow-only masks produced the blank cream basemap in the field).
        return MapGeo.classifyAmapBase(raw, w: size, h: size).map { $0 == 1 ? 1 : 0 }
    }
}
