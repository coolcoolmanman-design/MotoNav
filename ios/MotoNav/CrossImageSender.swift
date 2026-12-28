#if canImport(UIKit)
import UIKit
import Foundation

/// 把高德「路口放大图」转成圆屏能直接贴的真 16 色自适应索引图，分两段发（预览 + 全图），昼夜配色自动优化。
///
/// iOS 0.16.2.242 / musicA.232 重构（修复色彩失真、夜间道路看不清、浮窗偏小）：
/// 1. **真 16 色中位切分 + K-Means 量化（ver=1）**：不再把整图强压成「4 灰 + 2 彩槽」，
///    12 个自适应自然色槽 + 4 个高对比度/高饱和保真槽（白箭头、指引蓝/绿路线、橙黄转向标、路牌青绿），
///    完整保留原图色彩层次，彻底告别绿地/天空劫持色槽与道路/箭头撞色。
/// 2. **夜间道路可见度增强（不反相、不偏色）**：
///    - 夜间深底原图：对暗灰沥青路面（lum 18~110）做定向提亮曲线，把路面/分道线从深背景清晰拉出；
///    - 夜间高德仍给浅底/实景图：压低刺眼亮白背景防炫光，保留真彩色路牌与指引箭头并轻提对比度；
///    - 白天：保持高德原生真彩与清晰路面边界。
/// 3. **两段下发**：先发 136×75 预览（prio 20）秒出图，紧接着补 272×150 全图（prio 10），圆屏端放大至 256×141 / 304×168。
enum CrossImageSender {
    static let W = 272
    static let H = 150
    static let PW = 136
    static let PH = 75
    static let bulkType = 9          // 全图
    static let prevType = 10         // 预览
    static let PAL_N = 16            // 0.16.2.242：满血 16 色（ver=1，固件原生兼容且零去饱和失真）

    private static var lastHash: UInt64 = 0
    private static var lastSize = 0
    private static var lastId = 0
    private static var sent = 0
    private static var lastImage: UIImage?
    private static var pendingHide: DispatchWorkItem?
    private static let queue = DispatchQueue(label: "motonav.cross", qos: .userInitiated)

    @discardableResult
    static func send(_ image: UIImage) -> String {
        guard Settings.shared.crossOn else { return "路口放大图已关闭" }
        guard !Settings.crossHiddenThemes.contains(Settings.shared.theme) else { return "该样式下路口放大图自动隐藏" }
        cancelPendingHide()
        let night = Settings.shared.paletteNight
        lastImage = image
        queue.async {
            guard let rgb = prepareScene(image, night: night) else { return }
            let pal = buildPalette16(rgb)

            let prevIdx = downsampleIndex(rgb, pal: pal)
            let prevPacket = encode(prevIdx, w: PW, h: PH, pal: pal)

            let fullIdx = mapIndex(rgb, pal: pal)
            let fullPacket = encode(fullIdx, w: W, h: H, pal: pal)
            let hash = fnv(fullIdx) ^ (night ? 0x9e3779b97f4a7c15 : 0)

            DispatchQueue.main.async {
                if hash == lastHash && fullPacket.count == lastSize { return }
                lastHash = hash; lastSize = fullPacket.count
                lastId = (lastId + 1) & 0xFF
                sent += 1
                BleLink.shared.sendBulk(type: bulkType, id: lastId, data: fullPacket, prio: 10, pumpNow: false)
                BleLink.shared.sendBulk(type: prevType, id: lastId, data: prevPacket, prio: 20, pumpNow: true)
                print("[Cross] 已下发 #\(sent) 16色 预览\(prevPacket.count / 1024)KB 全图\(fullPacket.count / 1024)KB id=\(lastId)")
                NaviBridge.shared.crossDebug += " | 已下发(16色) 预览\(prevPacket.count / 1024)KB 全图\(fullPacket.count / 1024)KB id=\(lastId)"
            }
        }
        return "路口图处理中"
    }

    static func onPaletteChanged() {
        DispatchQueue.main.async {
            guard let img = CrossImageSender.lastImage else { return }
            _ = CrossImageSender.send(img)
        }
    }

    static func hide() {
        cancelPendingHide()
        let work = DispatchWorkItem {
            BleLink.shared.cancelBulk(type: bulkType)
            BleLink.shared.cancelBulk(type: prevType)
            lastHash = 0; lastSize = 0; lastImage = nil
            BleLink.shared.send("#CXH")
            pendingHide = nil
        }
        pendingHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private static func cancelPendingHide() {
        pendingHide?.cancel()
        pendingHide = nil
    }

    // MARK: - 真彩昼夜场景调优（保留自然色相 + 提升夜间道路对比）

    private static func prepareScene(_ image: UIImage, night: Bool) -> [UInt8]? {
        guard let cg = image.cgImage else { return nil }
        let bg: (UInt8, UInt8, UInt8) = night ? (16, 22, 32) : (238, 240, 244)
        var rgba = [UInt8](repeating: 0, count: W * H * 4)
        guard let ctx = CGContext(data: &rgba, width: W, height: H, bitsPerComponent: 8,
                                  bytesPerRow: W * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: Double(bg.0) / 255, green: Double(bg.1) / 255,
                                 blue: Double(bg.2) / 255, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))

        var lumSum = 0.0
        var lumCnt = 0
        let total = W * H
        for i in stride(from: 0, to: total, by: 4) where rgba[i * 4 + 3] >= 110 {
            let r = Double(rgba[i * 4]), g = Double(rgba[i * 4 + 1]), b = Double(rgba[i * 4 + 2])
            lumSum += 0.299 * r + 0.587 * g + 0.114 * b
            lumCnt += 1
        }
        let srcDark = lumCnt > 0 && (lumSum / Double(lumCnt)) < 118.0

        var out = [UInt8](repeating: 0, count: total * 3)
        for i in 0..<total {
            let a = rgba[i * 4 + 3]
            if a < 110 {
                out[i * 3] = bg.0; out[i * 3 + 1] = bg.1; out[i * 3 + 2] = bg.2
                continue
            }
            var r = Double(rgba[i * 4])
            var g = Double(rgba[i * 4 + 1])
            var b = Double(rgba[i * 4 + 2])
            let mx = max(r, max(g, b))
            let mn = min(r, min(g, b))
            let ch = mx - mn
            let lum = 0.299 * r + 0.587 * g + 0.114 * b

            if night {
                if srcDark {
                    // 夜间深底图：定向抬升暗灰路面（lum 16~115）亮度，拉开道路与深底背景的层次，
                    // 同时保护高饱和指引线/路牌色相不漂移、白字白箭头清晰通透。
                    if ch < 36 {
                        if lum > 14 && lum < 125 {
                            let bell = sin(min(1.0, max(0.0, (lum - 14.0) / 111.0)) * Double.pi)
                            let lift = 28.0 * bell
                            r += lift; g += lift * 1.03; b += lift * 1.08   // 微微冷蓝灰，夜间路面更清晰
                        } else if lum >= 125 {
                            let boost = 1.0 + 0.12 * ((lum - 125.0) / 130.0)
                            r *= boost; g *= boost; b *= boost
                        }
                    } else {
                        // 彩色像素（蓝绿路线/路牌/橙红标）：适度提亮并微增饱和度
                        let targetLum = max(lum, min(225.0, lum * 1.18 + 22.0))
                        let k = lum > 1.0 ? targetLum / lum : 1.0
                        r *= k; g *= k; b *= k
                        let nl = 0.299 * r + 0.587 * g + 0.114 * b
                        r = nl + (r - nl) * 1.14
                        g = nl + (g - nl) * 1.14
                        b = nl + (b - nl) * 1.14
                    }
                } else {
                    // 夜间但高德推了浅底/白天实景图：不暴力反相（防路牌和天空变脏色），
                    // 改为「防眩光降亮 + 增强路面边线对比 + 保真彩色指引」。
                    if ch < 32 {
                        // 亮白天空/浅底温和压暗至 165~198，路面中灰拉开层次
                        let mapped: Double
                        if lum > 185.0 {
                            mapped = 148.0 + (lum - 185.0) * 0.65
                        } else if lum < 90.0 {
                            mapped = max(24.0, lum * 0.85 + 14.0)
                        } else {
                            mapped = 90.0 + (lum - 90.0) * 0.62
                        }
                        let k = lum > 1.0 ? mapped / lum : 1.0
                        r *= k; g *= k; b *= k
                    } else {
                        // 保留鲜明真彩，仅防过亮刺眼
                        let scale = lum > 205.0 ? 0.88 : 1.0
                        let nl = 0.299 * r + 0.587 * g + 0.114 * b
                        r = (nl + (r - nl) * 1.12) * scale
                        g = (nl + (g - nl) * 1.12) * scale
                        b = (nl + (b - nl) * 1.12) * scale
                    }
                }
            } else {
                // 白天：保留高德原图真彩，仅做轻度户外阳光对比增强（中灰微拉对比 + 轻微清透饱和）
                let nl = lum
                if ch >= 36 {
                    r = nl + (r - nl) * 1.10
                    g = nl + (g - nl) * 1.10
                    b = nl + (b - nl) * 1.10
                } else {
                    let c = (lum - 128.0) * 1.08 + 128.0
                    let delta = c - lum
                    r += delta; g += delta; b += delta
                }
            }

            out[i * 3]     = UInt8(max(0, min(255, Int(r.rounded()))))
            out[i * 3 + 1] = UInt8(max(0, min(255, Int(g.rounded()))))
            out[i * 3 + 2] = UInt8(max(0, min(255, Int(b.rounded()))))
        }
        return out
    }

    // MARK: - 真 16 色自适应量化（12 槽中位切分 + 4 槽高对比/高饱和保真 + 3 轮 K-Means 精修）

    private struct Px {
        let r: Int
        let g: Int
        let b: Int
    }

    private static func buildPalette16(_ rgb: [UInt8]) -> [(Int, Int, Int)] {
        let total = W * H
        var samples: [Px] = []
        samples.reserveCapacity(total / 3 + 16)
        var vividSamples: [Px] = []
        vividSamples.reserveCapacity(2048)

        var brightSum = (0, 0, 0), brightCnt = 0
        for i in stride(from: 0, to: total, by: 3) {
            let r = Int(rgb[i * 3]), g = Int(rgb[i * 3 + 1]), b = Int(rgb[i * 3 + 2])
            let px = Px(r: r, g: g, b: b)
            samples.append(px)
            let mx = max(r, max(g, b)), mn = min(r, min(g, b))
            if mx - mn >= 52 && mx >= 75 {
                vividSamples.append(px)
            } else if mn >= 205 {
                brightSum.0 += r; brightSum.1 += g; brightSum.2 += b; brightCnt += 1
            }
        }
        if samples.isEmpty { return Array(repeating: (0, 0, 0), count: PAL_N) }

        // 1) 主体 12 槽中位切分（覆盖底色、路面、车道标线、阴影、路牌）
        var buckets: [[Px]] = [samples]
        let baseTarget = vividSamples.isEmpty ? PAL_N : (brightCnt > 12 ? 12 : 13)
        while buckets.count < baseTarget {
            var splitIdx = -1
            var bestScore = -1
            var bestAxis = 0
            for (bi, bk) in buckets.enumerated() where bk.count >= 16 {
                var rLo = 255, rHi = 0, gLo = 255, gHi = 0, bLo = 255, bHi = 0
                for p in bk {
                    if p.r < rLo { rLo = p.r }; if p.r > rHi { rHi = p.r }
                    if p.g < gLo { gLo = p.g }; if p.g > gHi { gHi = p.g }
                    if p.b < bLo { bLo = p.b }; if p.b > bHi { bHi = p.b }
                }
                let wr = (rHi - rLo) * 2, wg = (gHi - gLo) * 3, wb = (bHi - bLo)
                let span = max(wr, max(wg, wb))
                if span < 12 { continue }
                let score = span * (bk.count > 200 ? 200 + (bk.count - 200) / 4 : bk.count)
                if score > bestScore {
                    bestScore = score; splitIdx = bi
                    bestAxis = (wg >= wr && wg >= wb) ? 1 : (wr >= wb ? 0 : 2)
                }
            }
            if splitIdx < 0 { break }
            var bk = buckets.remove(at: splitIdx)
            switch bestAxis {
            case 0: bk.sort { $0.r < $1.r }
            case 1: bk.sort { $0.g < $1.g }
            default: bk.sort { $0.b < $1.b }
            }
            let mid = bk.count / 2
            buckets.append(Array(bk[0..<mid]))
            buckets.append(Array(bk[mid..<bk.count]))
        }

        var centers: [(Int, Int, Int)] = buckets.map { bk in
            var sr = 0, sg = 0, sb = 0
            for p in bk { sr += p.r; sg += p.g; sb += p.b }
            let n = max(1, bk.count)
            return (sr / n, sg / n, sb / n)
        }

        // 2) 保底保留纯白/高亮白槽（让细白箭头与路牌文字绝不被灰路面吞掉）
        if brightCnt > 12 && centers.count < PAL_N {
            let wc = (brightSum.0 / brightCnt, brightSum.1 / brightCnt, brightSum.2 / brightCnt)
            if centers.allSatisfy({ colorDistSq($0, wc) > 900 }) {
                centers.append(wc)
            }
        }

        // 3) 剩余色槽按「最远高饱和彩点」补齐（精准锁定导航蓝/绿路线、橙黄箭头、绿牌/蓝牌）
        while centers.count < PAL_N && !vividSamples.isEmpty {
            var bestPx: Px?
            var bestD = 1200
            for p in vividSamples {
                var minD = Int.max
                for c in centers {
                    let d = colorDistSq((p.r, p.g, p.b), c)
                    if d < minD { minD = d }
                }
                if minD > bestD { bestD = minD; bestPx = p }
            }
            guard let chosen = bestPx else { break }
            centers.append((chosen.r, chosen.g, chosen.b))
        }

        while centers.count < PAL_N {
            centers.append(centers.last ?? (0, 0, 0))
        }

        // 4) 3 轮快速 K-Means 精修，使 16 色精准贴合真实像素簇中心（高饱和像素加权防被灰区拉偏）
        for _ in 0..<3 {
            var sr = [Int](repeating: 0, count: PAL_N)
            var sg = [Int](repeating: 0, count: PAL_N)
            var sb = [Int](repeating: 0, count: PAL_N)
            var sw = [Int](repeating: 0, count: PAL_N)
            for p in samples {
                let idx = nearest16(p.r, p.g, p.b, centers)
                let ch = max(p.r, max(p.g, p.b)) - min(p.r, min(p.g, p.b))
                let w = ch >= 55 ? 3 : 1
                sr[idx] += p.r * w; sg[idx] += p.g * w; sb[idx] += p.b * w; sw[idx] += w
            }
            for k in 0..<PAL_N where sw[k] > 0 {
                centers[k] = (sr[k] / sw[k], sg[k] / sw[k], sb[k] / sw[k])
            }
        }
        return centers
    }

    @inline(__always)
    private static func colorDistSq(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
        let dr = a.0 - b.0, dg = a.1 - b.1, db = a.2 - b.2
        return dr * dr * 2 + dg * dg * 4 + db * db
    }

    @inline(__always)
    private static func nearest16(_ r: Int, _ g: Int, _ b: Int, _ pal: [(Int, Int, Int)]) -> Int {
        var best = 0, bestD = Int.max
        for i in 0..<pal.count {
            let c = pal[i]
            let dr = r - c.0, dg = g - c.1, db = b - c.2
            let d = dr * dr * 2 + dg * dg * 4 + db * db
            if d < bestD { bestD = d; best = i }
        }
        return best
    }

    private static func mapIndex(_ rgb: [UInt8], pal: [(Int, Int, Int)]) -> [UInt8] {
        let total = W * H
        var out = [UInt8](repeating: 0, count: total)
        for i in 0..<total {
            out[i] = UInt8(nearest16(Int(rgb[i * 3]), Int(rgb[i * 3 + 1]), Int(rgb[i * 3 + 2]), pal))
        }
        return out
    }

    /// 预览：2×2 区域优先保留最饱和/高对比像素特征，避免细指引箭头与车道线被平均糊掉
    private static func downsampleIndex(_ rgb: [UInt8], pal: [(Int, Int, Int)]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: PW * PH)
        for y in 0..<PH {
            for x in 0..<PW {
                var rSum = 0, gSum = 0, bSum = 0
                var bestCh = -1
                var bestR = 0, bestG = 0, bestB = 0
                for dy in 0..<2 {
                    let sy = min(H - 1, y * 2 + dy)
                    for dx in 0..<2 {
                        let sx = min(W - 1, x * 2 + dx)
                        let i = (sy * W + sx) * 3
                        let r = Int(rgb[i]), g = Int(rgb[i + 1]), b = Int(rgb[i + 2])
                        rSum += r; gSum += g; bSum += b
                        let ch = max(r, max(g, b)) - min(r, min(g, b))
                        if ch > bestCh { bestCh = ch; bestR = r; bestG = g; bestB = b }
                    }
                }
                if bestCh >= 65 {
                    out[y * PW + x] = UInt8(nearest16(bestR, bestG, bestB, pal))
                } else {
                    out[y * PW + x] = UInt8(nearest16(rSum / 4, gSum / 4, bSum / 4, pal))
                }
            }
        }
        return out
    }

    // MARK: - 打包（ver=1，完整 16 色 RGB565 + nibble RLE，原生兼容固件）

    private static func encode(_ idx: [UInt8], w: Int, h: Int, pal: [(Int, Int, Int)]) -> Data {
        var b = [UInt8]()
        b.reserveCapacity(idx.count / 3 + 64)
        b.append(0x58); b.append(1)                                // ver=1：完整 16 色真彩调色板
        b.append(UInt8(w & 0xFF)); b.append(UInt8(w >> 8))
        b.append(UInt8(h & 0xFF)); b.append(UInt8(h >> 8))
        for i in 0..<16 {
            let c = i < pal.count ? pal[i] : (0, 0, 0)
            let r = UInt16(c.0), g = UInt16(c.1), bl = UInt16(c.2)
            let v: UInt16 = (r >> 3) << 11 | (g >> 2) << 5 | (bl >> 3)
            b.append(UInt8(v & 0xFF)); b.append(UInt8(v >> 8))
        }
        var i = 0
        let n = idx.count
        while i < n {
            let c = idx[i] & 15
            var run = 1
            while i + run < n && run < 271 && (idx[i + run] & 15) == c { run += 1 }
            if run <= 15 { b.append(UInt8((run - 1) << 4) | c) }
            else { b.append(0xF0 | c); b.append(UInt8(run - 16)) }
            i += run
        }
        return Data(b)
    }

    private static func fnv(_ idx: [UInt8]) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for v in idx { h = (h ^ UInt64(v)) &* 0x100000001b3 }
        return h
    }
}
#endif
