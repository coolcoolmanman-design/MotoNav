import Foundation

struct RasterResult { let bytes: Data; let tiles: Int; let fromCache: Int }

/// 0.16.2.248：高清卫星图编码器（默认 2.0 m/px，去除破坏锐度的 3×3 预模糊，改为 K-Means 16 色聚类 + 轻度 3×3 众数去噪 + 超体积自适应降档）。
enum SatelliteRaster {
    static let SAT_MPP = 2.0

    static func encode(_ f: MapGeo.Frame, cx: Double, cy: Double, half: Double, raw: [UInt32],
                       shouldCancel: () -> Bool) throws -> RasterResult {
        if shouldCancel() { throw MapProcessingError.cancelled }
        let n = Int((2 * half / SAT_MPP).rounded())
        guard n >= 16, raw.count == n * n else { throw MapProcessingError.invalid("高德卫星图尺寸不正确") }
        let x0 = Int((cx - half).rounded()), y0 = Int((cy + half).rounded())
        let bytes = try encodeAdaptive(raw: raw, srcW: n, srcH: n, frameId: f.id, x0: x0, y0: y0, half: half, shouldCancel: shouldCancel)
        return RasterResult(bytes: bytes, tiles: 1, fromCache: 0)
    }

    /// 通用高清卫星图自适应编码：优先 800²@2.0m/px（超 300KB 自动退 640²@2.5m/px → 512²@3.125m/px），兼顾高清锐度与 BLE 传输速度。
    static func encodeAdaptive(raw: [UInt32], srcW: Int, srcH: Int, frameId: Int, x0: Int, y0: Int, half: Double,
                               shouldCancel: () -> Bool) throws -> Data {
        let targets: [Int] = [800, 640, 512].filter { $0 <= max(srcW, srcH) }
        let tryList = targets.isEmpty ? [min(srcW, srcH)] : targets
        var lastBytes: Data?
        for n in tryList {
            if shouldCancel() { throw MapProcessingError.cancelled }
            let mpp = (2.0 * half) / Double(n)
            let pixels = resampleCrisp(raw, w: srcW, h: srcH, to: n)
            let (idx, pal) = quantizeKMeans16(pixels, n: n, shouldCancel: shouldCancel)
            let clean = MapStyles.modeFilter16(idx, size: n)
            let bytes = MapGeo.encodeRaster(frameId: frameId, x0: x0, y0: y0, w: n, h: n,
                                            mmPerPx: Int((mpp * 1000.0).rounded()), idx: clean, pal: pal)
            if bytes.count <= 300_000 { return bytes }
            lastBytes = bytes
        }
        if let lastBytes, lastBytes.count <= 480_000 { return lastBytes }
        throw MapProcessingError.invalid("卫星图压缩后 \((lastBytes?.count ?? 0) / 1024) KB，超过圆屏缓冲")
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
