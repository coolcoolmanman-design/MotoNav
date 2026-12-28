import Foundation

/// 0.16.2.237：样式 19「立体城市3D」专用矢量多边形 3D 棱柱编码器（'B''3''D''1'，走 bulk type 1）。
/// - 从 1200×1200（2m/px）建筑语义栅格中提取独立建筑连通域；
/// - 超大粘连地块自动按街坊庭院网格切分为均衡单体楼栋，彻底杜绝巨型蓝板；
/// - 中小与规整建筑采用主成分分析（PCA）提取沿街朝向旋转外接矩形（OBB，4 顶点，边缘笔直无锯齿）；
/// - L 型、弧形及体育场等异形大建筑采用网格半边外轮廓追踪 + 顶点平滑 + Douglas-Peucker 简化（4..14 顶点）；
/// - 楼高由世界坐标空间哈希与占地面积/类型确定性生成，跨地图块无缝切换不跳高。
enum Bld3DEncoder {
    struct Output {
        let data: Data
        let buildings: Int
        let vertices: Int
    }

    private struct Candidate {
        let vertsQ: [(x: Int16, y: Int16)]   // 逆时针世界坐标 (East, North)，相对 (ox, oy)，单位 0.25m
        let heightM: UInt8
        let dist2Center: Double
    }

    static func build(frameId: Int, idx: [UInt8], w: Int, h: Int,
                      x0: Int, y0: Int, mpp: Double = 2.0,
                      maxBuildings: Int = 720, maxVertices: Int = 6800) -> Output? {
        guard w >= 16, h >= 16, idx.count == w * h else { return nil }

        let ox = x0 + Int((Double(w) * mpp * 0.5).rounded())
        let oy = y0 - Int((Double(h) * mpp * 0.5).rounded())
        let centerGx = Double(w) * 0.5
        let centerGy = Double(h) * 0.5

        var state = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let c = idx[i]
            if (c >= 4 && c <= 7) || c == 11 || c == 12 { state[i] = 1 }
        }

        var queue = [Int]()
        queue.reserveCapacity(4096)
        var candidates = [Candidate]()
        candidates.reserveCapacity(512)

        for start in 0..<(w * h) where state[start] == 1 {
            queue.removeAll(keepingCapacity: true)
            queue.append(start)
            state[start] = 2
            var head = 0
            var minX = start % w, maxX = minX
            var minY = start / w, maxY = minY
            var tallVotes = 0

            while head < queue.count {
                let p = queue[head]; head += 1
                let px = p % w, py = p / w
                if px < minX { minX = px }
                if px > maxX { maxX = px }
                if py < minY { minY = py }
                if py > maxY { maxY = py }
                let rawC = idx[p]
                if rawC == 11 || rawC == 12 { tallVotes += 1 }

                if px > 0 && state[p - 1] == 1 { state[p - 1] = 2; queue.append(p - 1) }
                if px + 1 < w && state[p + 1] == 1 { state[p + 1] = 2; queue.append(p + 1) }
                if py > 0 && state[p - w] == 1 { state[p - w] = 2; queue.append(p - w) }
                if py + 1 < h && state[p + w] == 1 { state[p + w] = 2; queue.append(p + w) }
            }

            let count = queue.count
            let bw = maxX - minX + 1
            let bh = maxY - minY + 1
            if count < 6 || bw < 2 || bh < 2 { continue }

            // 超大合并街区（>128m 或 >2200px）：按庭院街坊网格拆分为均衡单体建筑，既防巨型蓝板又不留空洞
            if bw > 64 || bh > 64 || count > 2200 {
                let subCells = subdivideLargeParcel(pixels: queue, w: w, minX: minX, minY: minY, bw: bw, bh: bh)
                for sub in subCells {
                    if let cand = vectorizeComponent(pixels: sub.pixels, w: w,
                                                     minX: sub.minX, maxX: sub.maxX,
                                                     minY: sub.minY, maxY: sub.maxY,
                                                     isTallHint: tallVotes * 2 >= count,
                                                     x0: x0, y0: y0, ox: ox, oy: oy, mpp: mpp,
                                                     centerGx: centerGx, centerGy: centerGy) {
                        candidates.append(cand)
                    }
                }
            } else {
                if let cand = vectorizeComponent(pixels: queue, w: w,
                                                 minX: minX, maxX: maxX,
                                                 minY: minY, maxY: maxY,
                                                 isTallHint: tallVotes * 2 >= count,
                                                 x0: x0, y0: y0, ox: ox, oy: oy, mpp: mpp,
                                                 centerGx: centerGx, centerGy: centerGy) {
                    candidates.append(cand)
                }
            }
        }

        guard !candidates.isEmpty else { return nil }

        // 优先保留靠近地图块中心及地标高层建筑，确保全视角覆盖均匀
        candidates.sort { a, b in
            let sa = sqrt(a.dist2Center) - Double(a.heightM) * 0.6
            let sb = sqrt(b.dist2Center) - Double(b.heightM) * 0.6
            return sa < sb
        }

        var selected = [Candidate]()
        selected.reserveCapacity(min(maxBuildings, candidates.count))
        var totalVerts = 0
        for c in candidates {
            if selected.count >= maxBuildings { break }
            if totalVerts + c.vertsQ.count > maxVertices { continue }
            selected.append(c)
            totalVerts += c.vertsQ.count
        }
        guard !selected.isEmpty else { return nil }

        var out = Data()
        out.reserveCapacity(16 + selected.count * 2 + totalVerts * 4)
        out.append(contentsOf: [UInt8(ascii: "B"), UInt8(ascii: "3"), UInt8(ascii: "D"), UInt8(ascii: "1")])
        appendU16(&out, UInt16(frameId & 0xFFFF))
        appendI32(&out, Int32(clamping: ox))
        appendI32(&out, Int32(clamping: oy))
        appendU16(&out, UInt16(selected.count))

        for b in selected {
            out.append(b.heightM)
            out.append(UInt8(b.vertsQ.count))
            for v in b.vertsQ {
                appendI16(&out, v.x)
                appendI16(&out, v.y)
            }
        }
        return Output(data: out, buildings: selected.count, vertices: totalVerts)
    }

    // MARK: - 超大粘连地块街坊细分

    private struct SubComponent {
        let pixels: [Int]
        let minX: Int, maxX: Int, minY: Int, maxY: Int
    }

    private static func subdivideLargeParcel(pixels: [Int], w: Int,
                                             minX: Int, minY: Int, bw: Int, bh: Int) -> [SubComponent] {
        // 18×22px（36m×44m）建筑单元 + 4px（8m）街巷间距
        let stepX = 22, bodyX = 18
        let stepY = 26, bodyY = 22
        var local = [UInt8](repeating: 0, count: bw * bh)
        for p in pixels {
            let lx = (p % w) - minX
            let ly = (p / w) - minY
            if (lx % stepX) < bodyX && (ly % stepY) < bodyY {
                local[ly * bw + lx] = 1
            }
        }
        var results = [SubComponent]()
        var q = [Int]()
        q.reserveCapacity(512)
        for idx0 in 0..<(bw * bh) where local[idx0] == 1 {
            q.removeAll(keepingCapacity: true)
            q.append(idx0)
            local[idx0] = 2
            var head = 0
            var sx0 = idx0 % bw, sx1 = sx0
            var sy0 = idx0 / bw, sy1 = sy0
            var worldPixels = [Int]()
            while head < q.count {
                let cur = q[head]; head += 1
                let lx = cur % bw, ly = cur / bw
                if lx < sx0 { sx0 = lx }
                if lx > sx1 { sx1 = lx }
                if ly < sy0 { sy0 = ly }
                if ly > sy1 { sy1 = ly }
                worldPixels.append((minY + ly) * w + (minX + lx))
                if lx > 0 && local[cur - 1] == 1 { local[cur - 1] = 2; q.append(cur - 1) }
                if lx + 1 < bw && local[cur + 1] == 1 { local[cur + 1] = 2; q.append(cur + 1) }
                if ly > 0 && local[cur - bw] == 1 { local[cur - bw] = 2; q.append(cur - bw) }
                if ly + 1 < bh && local[cur + bw] == 1 { local[cur + bw] = 2; q.append(cur + bw) }
            }
            if worldPixels.count >= 8 && (sx1 - sx0 + 1) >= 2 && (sy1 - sy0 + 1) >= 2 {
                results.append(SubComponent(pixels: worldPixels,
                                            minX: minX + sx0, maxX: minX + sx1,
                                            minY: minY + sy0, maxY: minY + sy1))
            }
        }
        return results
    }

    // MARK: - 单栋建筑轮廓矢量化（PCA 旋转矩形 + 异形边界平滑简化）

    private static func vectorizeComponent(pixels: [Int], w: Int,
                                           minX: Int, maxX: Int, minY: Int, maxY: Int,
                                           isTallHint: Bool,
                                           x0: Int, y0: Int, ox: Int, oy: Int, mpp: Double,
                                           centerGx: Double, centerGy: Double) -> Candidate? {
        let n = Double(pixels.count)
        guard n >= 6 else { return nil }

        var meanX = 0.0, meanY = 0.0
        for p in pixels {
            meanX += Double(p % w) + 0.5
            meanY += Double(p / w) + 0.5
        }
        meanX /= n
        meanY /= n

        var cxx = 0.0, cyy = 0.0, cxy = 0.0
        for p in pixels {
            let dx = (Double(p % w) + 0.5) - meanX
            let dy = (Double(p / w) + 0.5) - meanY
            cxx += dx * dx
            cyy += dy * dy
            cxy += dx * dy
        }
        cxx /= n; cyy /= n; cxy /= n

        let theta = 0.5 * atan2(2.0 * cxy, cxx - cyy)
        let ct = cos(theta), st = sin(theta)
        var uMin = Double.greatestFiniteMagnitude, uMax = -Double.greatestFiniteMagnitude
        var vMin = Double.greatestFiniteMagnitude, vMax = -Double.greatestFiniteMagnitude
        for p in pixels {
            let dx = (Double(p % w) + 0.5) - meanX
            let dy = (Double(p / w) + 0.5) - meanY
            let u = dx * ct + dy * st
            let v = -dx * st + dy * ct
            if u < uMin { uMin = u }
            if u > uMax { uMax = u }
            if v < vMin { vMin = v }
            if v > vMax { vMax = v }
        }
        // 像素中心外扩半像素并轻微内缩 0.08px 消除栅格膨胀感
        let pad = 0.42
        uMin -= pad; uMax += pad
        vMin -= pad; vMax += pad

        let obbW = max(1.4, uMax - uMin)
        let obbH = max(1.4, vMax - vMin)
        let obbArea = obbW * obbH
        let bw = maxX - minX + 1, bh = maxY - minY + 1
        let aabbW = max(1.4, Double(bw) - 0.16)
        let aabbH = max(1.4, Double(bh) - 0.16)
        let aabbArea = aabbW * aabbH

        // 正北正东规整建筑防对角线像素噪点误偏转；斜街建筑则精确贴合斜街角度
        let useAxisAligned = (n / aabbArea >= 0.78) || (obbArea >= aabbArea * 0.94 && abs(sin(2.0 * theta)) < 0.25)
        let bestRectArea = useAxisAligned ? aabbArea : min(aabbArea, obbArea)
        let rectFill = n / max(1.0, bestRectArea)

        var gridPoly: [(x: Double, y: Double)] = []
        // 较大且非矩形的建筑（L 型、U 型、弧形建筑、圆形/椭圆体育场）走外轮廓多边形
        if pixels.count >= 44 && rectFill < 0.74 && bw >= 5 && bh >= 5 {
            if let traced = traceAndSimplifyContour(pixels: pixels, w: w, minX: minX, minY: minY, bw: bw, bh: bh) {
                gridPoly = traced
            }
        }

        if gridPoly.count < 4 {
            if useAxisAligned {
                let xL = Double(minX) + 0.08, xR = Double(maxX + 1) - 0.08
                let yT = Double(minY) + 0.08, yB = Double(maxY + 1) - 0.08
                // 网格 (gx 东, gy 南) 顺时针 == 世界 (East, North) 逆时针
                gridPoly = [(xL, yB), (xR, yB), (xR, yT), (xL, yT)]
            } else {
                func toGrid(_ u: Double, _ v: Double) -> (x: Double, y: Double) {
                    (meanX + u * ct - v * st, meanY + u * st + v * ct)
                }
                gridPoly = [
                    toGrid(uMin, vMax),
                    toGrid(uMax, vMax),
                    toGrid(uMax, vMin),
                    toGrid(uMin, vMin),
                ]
            }
        }

        // 转换为相对 (ox, oy) 的 0.25m 世界坐标，并归一化为逆时针 (area > 0)
        var vertsQ = [(x: Int16, y: Int16)]()
        vertsQ.reserveCapacity(gridPoly.count)
        var qxMin: Int32 = Int32.max, qxMax: Int32 = Int32.min
        var qyMin: Int32 = Int32.max, qyMax: Int32 = Int32.min

        for pt in gridPoly {
            let wx = Double(x0) + pt.x * mpp
            let wy = Double(y0) - pt.y * mpp
            let qx = Int32(((wx - Double(ox)) * 4.0).rounded())
            let qy = Int32(((wy - Double(oy)) * 4.0).rounded())
            guard qx >= -32000 && qx <= 32000 && qy >= -32000 && qy <= 32000 else { return nil }
            let v = (x: Int16(qx), y: Int16(qy))
            if let last = vertsQ.last, last.x == v.x && last.y == v.y { continue }
            vertsQ.append(v)
            if qx < qxMin { qxMin = qx }
            if qx > qxMax { qxMax = qx }
            if qy < qyMin { qyMin = qy }
            if qy > qyMax { qyMax = qy }
        }
        if vertsQ.count >= 2, vertsQ.first!.x == vertsQ.last!.x, vertsQ.first!.y == vertsQ.last!.y {
            vertsQ.removeLast()
        }
        guard vertsQ.count >= 3, vertsQ.count <= 16 else { return nil }
        // 严格限制单栋跨度 <= 145m（580 quarter-meters），与固件 <600 门限双重保险
        guard (qxMax - qxMin) <= 580, (qyMax - qyMin) <= 580 else { return nil }

        var area2: Int64 = 0
        for i in 0..<vertsQ.count {
            let j = (i + 1 == vertsQ.count) ? 0 : i + 1
            area2 += Int64(vertsQ[i].x) * Int64(vertsQ[j].y) - Int64(vertsQ[j].x) * Int64(vertsQ[i].y)
        }
        if abs(area2) < 64 { return nil }   // < 2 m² 退化细条跳过
        if area2 < 0 { vertsQ.reverse() }

        // 按世界坐标空间哈希 + 建筑占地形态计算真实感建筑高度（跨瓦片稳定不跳变）
        let worldCx = Double(x0) + meanX * mpp
        let worldCy = Double(y0) - meanY * mpp
        let hx = Int(floor(worldCx / 12.0))
        let hy = Int(floor(worldCy / 12.0))
        var hsh = UInt32(bitPattern: Int32(truncatingIfNeeded: hx &* 73856093 ^ hy &* 19349663))
        hsh ^= hsh >> 13
        hsh &*= 0x5bd1e995
        hsh ^= hsh >> 15

        let areaM2 = n * mpp * mpp
        let maxSpanM = Double(max(qxMax - qxMin, qyMax - qyMin)) * 0.25
        let minSpanM = max(4.0, Double(min(qxMax - qxMin, qyMax - qyMin)) * 0.25)
        let aspect = maxSpanM / minSpanM

        let heightM: Int
        if areaM2 >= 2600 && aspect < 2.2 {
            // 大跨度低矮场馆/综合体裙房（如参考视频中的椭圆体育馆）
            heightM = 20 + Int(hsh % 11)
        } else if isTallHint || (areaM2 >= 620 && areaM2 < 2600) {
            // 高层写字楼 / 地标塔楼
            heightM = 31 + Int(hsh % 22)
        } else if areaM2 >= 220 {
            // 中层街坊商业/住宅
            heightM = 20 + Int(hsh % 15)
        } else {
            // 沿街低层建筑
            heightM = 13 + Int(hsh % 10)
        }

        let d2 = (meanX - centerGx) * (meanX - centerGx) + (meanY - centerGy) * (meanY - centerGy)
        return Candidate(vertsQ: vertsQ, heightM: UInt8(min(56, max(12, heightM))), dist2Center: d2)
    }

    // MARK: - 网格半边外轮廓追踪 + 阶梯平滑 + Douglas-Peucker 简化

    private static func traceAndSimplifyContour(pixels: [Int], w: Int,
                                                minX: Int, minY: Int, bw: Int, bh: Int) -> [(x: Double, y: Double)]? {
        let gw = bw + 2, gh = bh + 2
        var g = [UInt8](repeating: 0, count: gw * gh)
        for p in pixels {
            let lx = (p % w) - minX + 1
            let ly = (p / w) - minY + 1
            g[ly * gw + lx] = 1
        }
        // 轻量 3×3 闭运算填补 1px 凹坑毛刺
        for y in 1..<(gh - 1) {
            let row = y * gw
            for x in 1..<(gw - 1) where g[row + x] == 0 {
                let n4 = Int(g[row + x - 1] & 1) + Int(g[row + x + 1] & 1) + Int(g[row - gw + x] & 1) + Int(g[row + gw + x] & 1)
                if n4 >= 3 { g[row + x] = 3 }
            }
        }
        for i in 0..<g.count where g[i] == 3 { g[i] = 1 }

        // 寻找最顶行最左占据格 (sx, sy)
        var sx = -1, sy = -1
        outer: for y in 1..<(gh - 1) {
            for x in 1..<(gw - 1) where g[y * gw + x] == 1 {
                sx = x; sy = y
                break outer
            }
        }
        guard sx > 0, sy > 0 else { return nil }

        // 有向网格边（右手侧为建筑内部，左手侧为外部）：0=东, 1=南, 2=西, 3=北
        func hasEdge(_ vx: Int, _ vy: Int, _ dir: Int) -> Bool {
            switch dir {
            case 0: // (vx,vy) -> (vx+1,vy): 右=(vx,vy), 左=(vx,vy-1)
                return vx >= 0 && vx + 1 < gw && vy > 0 && vy < gh && g[vy * gw + vx] == 1 && g[(vy - 1) * gw + vx] == 0
            case 1: // (vx,vy) -> (vx,vy+1): 右=(vx-1,vy), 左=(vx,vy)
                return vx > 0 && vx < gw && vy >= 0 && vy + 1 < gh && g[vy * gw + (vx - 1)] == 1 && g[vy * gw + vx] == 0
            case 2: // (vx,vy) -> (vx-1,vy): 右=(vx-1,vy-1), 左=(vx-1,vy)
                return vx > 0 && vx < gw && vy > 0 && vy < gh && g[(vy - 1) * gw + (vx - 1)] == 1 && g[vy * gw + (vx - 1)] == 0
            default: // (vx,vy) -> (vx,vy-1): 右=(vx,vy-1), 左=(vx-1,vy-1)
                return vx > 0 && vx < gw && vy > 0 && vy < gh && g[(vy - 1) * gw + vx] == 1 && g[(vy - 1) * gw + (vx - 1)] == 0
            }
        }

        let dxStep = [1, 0, -1, 0]
        let dyStep = [0, 1, 0, -1]
        var loop = [(x: Double, y: Double)]()
        loop.reserveCapacity(128)
        var vx = sx, vy = sy, dir = 0
        let maxSteps = (bw + bh) * 8 + 32
        var steps = 0

        repeat {
            loop.append((Double(minX + vx - 1), Double(minY + vy - 1)))
            vx += dxStep[dir]
            vy += dyStep[dir]
            // 左转优先 -> 直行 -> 右转 -> 掉头，保持外边界最紧包围
            let tries = [(dir + 3) & 3, dir, (dir + 1) & 3, (dir + 2) & 3]
            var nextDir = -1
            for td in tries where hasEdge(vx, vy, td) {
                nextDir = td
                break
            }
            if nextDir < 0 { return nil }
            dir = nextDir
            steps += 1
            if steps > maxSteps { return nil }
        } while !(vx == sx && vy == sy && dir == 0)

        guard loop.count >= 6 else { return nil }

        // 2 轮拉普拉斯平滑消除 1px 阶梯锯齿，保留真实建筑折角与弧面
        var smoothed = loop
        for _ in 0..<2 {
            var next = smoothed
            let m = smoothed.count
            for i in 0..<m {
                let prev = smoothed[(i + m - 1) % m]
                let cur = smoothed[i]
                let nxt = smoothed[(i + 1) % m]
                next[i] = (0.25 * prev.x + 0.5 * cur.x + 0.25 * nxt.x,
                           0.25 * prev.y + 0.5 * cur.y + 0.25 * nxt.y)
            }
            smoothed = next
        }

        for eps in [1.10, 1.55, 2.15, 2.90, 3.80] {
            let simp = simplifyClosedPolygon(smoothed, epsilon: eps)
            if simp.count >= 4 && simp.count <= 14 {
                return simp
            }
        }
        return nil
    }

    static func simplifyClosedPolygon(_ pts: [(x: Double, y: Double)], epsilon: Double) -> [(x: Double, y: Double)] {
        let n = pts.count
        guard n > 4 else { return pts }
        // 选取距离最远的一对对径顶点作为闭合环切分锚点
        var i0 = 0
        var cx = 0.0, cy = 0.0
        for p in pts { cx += p.x; cy += p.y }
        cx /= Double(n); cy /= Double(n)
        var best0 = -1.0
        for (i, p) in pts.enumerated() {
            let d = (p.x - cx) * (p.x - cx) + (p.y - cy) * (p.y - cy)
            if d > best0 { best0 = d; i0 = i }
        }
        var i1 = (i0 + n / 2) % n
        var best1 = -1.0
        for (i, p) in pts.enumerated() where i != i0 {
            let d = (p.x - pts[i0].x) * (p.x - pts[i0].x) + (p.y - pts[i0].y) * (p.y - pts[i0].y)
            if d > best1 { best1 = d; i1 = i }
        }

        var chain1 = [(x: Double, y: Double)]()
        var idx = i0
        while true {
            chain1.append(pts[idx])
            if idx == i1 { break }
            idx = (idx + 1) % n
        }
        var chain2 = [(x: Double, y: Double)]()
        idx = i1
        while true {
            chain2.append(pts[idx])
            if idx == i0 { break }
            idx = (idx + 1) % n
        }

        let s1 = rdp(chain1, epsilon: epsilon)
        let s2 = rdp(chain2, epsilon: epsilon)
        var merged = Array(s1.dropLast()) + Array(s2.dropLast())
        // 合并近乎共线的相邻边（夹角偏转 < 10°）
        if merged.count > 4 {
            var cleaned = [(x: Double, y: Double)]()
            let m = merged.count
            for i in 0..<m {
                let a = merged[(i + m - 1) % m]
                let b = merged[i]
                let c = merged[(i + 1) % m]
                if perpDist(b, a, c) >= epsilon * 0.45 || cleaned.count + (m - i) <= 4 {
                    cleaned.append(b)
                }
            }
            if cleaned.count >= 4 { merged = cleaned }
        }
        return merged
    }

    private static func rdp(_ pts: [(x: Double, y: Double)], epsilon: Double) -> [(x: Double, y: Double)] {
        guard pts.count > 2 else { return pts }
        var maxDist = 0.0
        var split = 0
        let first = pts.first!, last = pts.last!
        for i in 1..<(pts.count - 1) {
            let d = perpDist(pts[i], first, last)
            if d > maxDist { maxDist = d; split = i }
        }
        if maxDist > epsilon {
            let left = rdp(Array(pts[0...split]), epsilon: epsilon)
            let right = rdp(Array(pts[split..<pts.count]), epsilon: epsilon)
            return Array(left.dropLast()) + right
        }
        return [first, last]
    }

    private static func perpDist(_ p: (x: Double, y: Double),
                                 _ a: (x: Double, y: Double),
                                 _ b: (x: Double, y: Double)) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        if len2 < 1e-9 { return hypot(p.x - a.x, p.y - a.y) }
        return abs(dy * p.x - dx * p.y + b.x * a.y - b.y * a.x) / sqrt(len2)
    }

    // MARK: - Little-Endian Wire Helpers

    private static func appendU16(_ d: inout Data, _ v: UInt16) {
        d.append(UInt8(v & 0xFF))
        d.append(UInt8(v >> 8))
    }

    private static func appendI16(_ d: inout Data, _ v: Int16) {
        appendU16(&d, UInt16(bitPattern: v))
    }

    private static func appendI32(_ d: inout Data, _ v: Int32) {
        let u = UInt32(bitPattern: v)
        d.append(UInt8(u & 0xFF))
        d.append(UInt8((u >> 8) & 0xFF))
        d.append(UInt8((u >> 16) & 0xFF))
        d.append(UInt8((u >> 24) & 0xFF))
    }
}
