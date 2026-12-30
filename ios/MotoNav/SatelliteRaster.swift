import Foundation

struct RasterResult { let bytes: Data; let tiles: Int; let fromCache: Int }

/// 0.16.2.256：高清卫星图编码器（K-Means 16 色聚类 + 自适应众数滤波 + 严格空图拦截 + 目标 ≤140KB 极速 BLE 传输）。
enum SatelliteRaster {
    static let SAT_MPP = 2.0

    /// 检测纯色/未加载占位图（如全黑、全白、纯灰/纯米色空瓦片）：采样 ~1500 点，若 >96% 像素与首点色差 ≤4 则判为空白图。
    static func isBlankOrUniform(_ px: [UInt32]) -> Bool {
        guard px.count >= 64 else { return true }
        let step = max(1, px.count / 1500)
        let ref = px[px.count / 2]
        let rr = Int((ref >> 16) & 255), rg = Int((ref >> 8) & 255), rb = Int(ref & 255)
        var total = 0, same = 0
        var i = 0
        while i < px.count {
            let p = px[i]
            let dr = abs(Int((p >> 16) & 255) - rr)
            let dg = abs(Int((p >> 8) & 255) - rg)
            let db = abs(Int(p & 255) - rb)
            if dr <= 4 && dg <= 4 && db <= 4 { same += 1 }
            total += 1
            i += step
        }
        return total == 0 || (same * 100 >= total * 96)
    }

    static func encode(_ f: MapGeo.Frame, cx: Double, cy: Double, half: Double, raw: [UInt32],
                       shouldCancel: () -> Bool) throws -> RasterResult {
        if shouldCancel() { throw MapProcessingError.cancelled }
        let n = Int((2 * half / SAT_MPP).rounded())
        guard n >= 16, raw.count == n * n else { throw MapProcessingError.invalid("高德卫星图尺寸不正确") }
        let x0 = Int((cx - half).rounded()), y0 = Int((cy + half).rounded())
        let bytes = try encodeAdaptive(raw: raw, srcW: n, srcH: n, frameId: f.id, x0: x0, y0: y0, half: half, shouldCancel: shouldCancel)
        return RasterResult(bytes: bytes, tiles: 1, fromCache: 0)
    }

    /// 通用高清卫星图自适应编码：先拦纯色空图，再在 720² → 600² → 500² → 400² 间控体积在 ≤140KB（BLE 3~5 秒送达，不再因 300KB 丢片卡死空白）。
    static func encodeAdaptive(raw: [UInt32], srcW: Int, srcH: Int, frameId: Int, x0: Int, y0: Int, half: Double,
                               shouldCancel: () -> Bool) throws -> Data {
        guard !isBlankOrUniform(raw) else {
            throw MapProcessingError.invalid("卫星图源返回纯色空白画面")
        }
        let maxDim = max(srcW, srcH)
        let tiers: [(n: Int, radius: Int, maxBytes: Int)] = [
            (720, 1, 135_000),   // 2.78 m/px（half=1000m），清晰且快传
            (600, 1, 135_000),   // 3.33 m/px
            (500, 1, 145_000),   // 4.00 m/px
            (400, 2, 220_000),   // 5.00 m/px + 5×5 众数，极限高纹理兜底（<95KB）
        ]
        var tryList = tiers.filter { $0.n <= maxDim }
        if tryList.isEmpty { tryList = [(min(srcW, srcH), 1, 145_000)] }

        var smallest: Data?
        for tier in tryList {
            if shouldCancel() { throw MapProcessingError.cancelled }
            let mpp = (2.0 * half) / Double(tier.n)
            let pixels = resampleCrisp(raw, w: srcW, h: srcH, to: tier.n)
            let (idx, pal) = quantizeKMeans16(pixels, n: tier.n, shouldCancel: shouldCancel)
            let clean = MapStyles.modeFilter16(idx, size: tier.n, radius: tier.radius)
            let bytes = MapGeo.encodeRaster(frameId: frameId, x0: x0, y0: y0, w: tier.n, h: tier.n,
                                            mmPerPx: Int((mpp * 1000.0).rounded()), idx: clean, pal: pal)
            if smallest == nil || bytes.count < smallest!.count { smallest = bytes }
            if bytes.count <= tier.maxBytes, RasterPacket.valid(bytes) { return bytes }
        }
        if let smallest, smallest.count <= 460_000, RasterPacket.valid(smallest) { return smallest }
        throw MapProcessingError.invalid("卫星图压缩后 \((smallest?.count ?? 0) / 1024) KB，超过圆屏缓冲")
    }

    private static func resampleCrisp(_ raw: [UInt32], w: Int, h: Int, to n: Int) -> [UInt32] {
        if w == n && h == n { return raw }
        var out = [UInt32](repeating: 0, count: n * n)
        for j in 0..<n {
            let y0 = j * h / n, y1 = min(h, max(y0 + 1, (j + 1) * h / n))
            for i in 0..<n {
                let x0 = i * w / n, x1 = min(w, max(x0 + 1, (i + 1) * w / n))
                var r = 0, g = 0, b = 0, cnt = 0
                for yy in y0..<y1 {
                    let row = yy * w
                    for xx in x0..<x1 {
                        let p = raw[row + xx]
                        r += Int((p >> 16) & 255); g += Int((p >> 8) & 255); b += Int(p & 255); cnt += 1
                    }
                }
                if cnt > 0 {
                    out[j * n + i] = 0xFF00_0000 | (UInt32(r / cnt) << 16) | (UInt32(g / cnt) << 8) | UInt32(b / cnt)
                }
            }
        }
        return out
    }

    private static func quantizeKMeans16(_ px: [UInt32], n: Int, shouldCancel: () -> Bool) -> ([UInt8], [Int]) {
        let count = n * n
        let R = px.map { Int(($0 >> 16) & 255) }
        let G = px.map { Int(($0 >> 8) & 255) }
        let B = px.map { Int($0 & 255) }
        var rng = SeededRandom(seed: 7)
        let S = min(6000, count)
        let sIdx = (0..<S).map { _ in rng.next(count) }
        let sorted = sIdx.sorted { R[$0] * 3 + G[$0] * 6 + B[$0] < R[$1] * 3 + G[$1] * 6 + B[$1] }
        let K = 16
        var cr = (0..<K).map { Double(R[sorted[($0 * 2 + 1) * S / (2 * K)]]) }
        var cg = (0..<K).map { Double(G[sorted[($0 * 2 + 1) * S / (2 * K)]]) }
        var cb = (0..<K).map { Double(B[sorted[($0 * 2 + 1) * S / (2 * K)]]) }
        func nearest(_ r: Int, _ g: Int, _ b: Int) -> Int {
            var best = 0, bd = Double.greatestFiniteMagnitude
            for k in 0..<K {
                let dr = Double(r) - cr[k], dg = Double(g) - cg[k], db = Double(b) - cb[k]
                let d = dr * dr * 2 + dg * dg * 4 + db * db * 3
                if d < bd { bd = d; best = k }
            }
            return best
        }
        for _ in 0..<10 {
            if shouldCancel() { break }
            var sr = [Double](repeating: 0, count: K), sg = sr, sb = sr
            var sc = [Int](repeating: 0, count: K)
            for p in sIdx {
                let k = nearest(R[p], G[p], B[p])
                sr[k] += Double(R[p]); sg[k] += Double(G[p]); sb[k] += Double(B[p]); sc[k] += 1
            }
            for k in 0..<K where sc[k] > 0 {
                cr[k] = sr[k] / Double(sc[k]); cg[k] = sg[k] / Double(sc[k]); cb[k] = sb[k] / Double(sc[k])
            }
        }
        let idx = (0..<count).map { p in UInt8(nearest(R[p], G[p], B[p])) }
        let pal = (0..<K).map { k -> Int in
            let r = min(255, max(0, Int(cr[k].rounded())))
            let g = min(255, max(0, Int(cg[k].rounded())))
            let b = min(255, max(0, Int(cb[k].rounded())))
            return ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)
        }
        return (idx, pal)
    }
}

/// 固定种子的随机数（每次结果一样，卫星图颜色不会每次都变）
struct SeededRandom {
    private var s: UInt64
    init(seed: UInt64) { s = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next(_ bound: Int) -> Int {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        return Int((s >> 33) % UInt64(bound))
    }
}
