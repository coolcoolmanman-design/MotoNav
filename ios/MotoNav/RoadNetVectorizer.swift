import Foundation

/// 把栅格底图的道路标签层（RasterPacket 的 0/1/2/3 索引）矢量化成折线要素，
/// 走固件现成的 bulk type 1 通道给「矢量简图」画周边路网。
///
/// 为什么不直接下发栅格：栅格包是 100 KB 量级，BLE 实际吞吐约 5 KB/s，
/// 导航中持续发会挤掉路线和路口图。要素包只有 10 KB 量级，而且线条不随缩放糊掉。
///
/// 为什么不用高德的矢量数据：AMap 侧只有截图，底层道路就是一个分类索引图
/// （PX_ROAD = 1），所以"真实路网"只能从这张标签图里把中心线抽出来。
enum RoadNetVectorizer {

    /// 0.16.2.257：扩大至 1100m 半径（覆盖 2200m×2200m），确保单指缩放到 1100m 视野仍满屏无断边。
    static let windowM = 1100.0

    /// 骨架化前的降采样步长（原图 2 m/px × 2 = 4 m/px）。
    static let step = 2

    struct Output {
        let data: Data
        let lines: Int
        let points: Int
    }

    /// 一条抽出来的道路折线（平面米坐标）+ 量出来的宽度（米）
    private struct RoadLine {
        var pts: [Double]
        var width: Double
    }

    // MARK: - 入口

    static func build(frameId: Int, idx: [UInt8], w: Int, h: Int,
                      originX: Double, originY: Double, mpp: Double,
                      maxBytes: Int, maxFeat: Int) -> Output? {
        buildScene(frameId: frameId, idx: idx, w: w, h: h,
                   originX: originX, originY: originY, mpp: mpp,
                   includePolys: false, includeMinorRoads: false,
                   maxBytes: maxBytes, maxFeat: maxFeat)
    }

    /// 0.16.2.257：全矢量地面构建（Beeline 仅平滑分级路网；罪恶都市/立体城市3D 额外提取水系与公园多边形 + 全量支路 + Chaikin 拐角柔化）。
    static func buildScene(frameId: Int, idx: [UInt8], w: Int, h: Int,
                           originX: Double, originY: Double, mpp: Double,
                           includePolys: Bool, includeMinorRoads: Bool,
                           maxBytes: Int, maxFeat: Int) -> Output? {
        let maxR = max(16, min(w, h) / 2 - 4)
        let r = min(maxR, Int((windowM / mpp).rounded()))
        guard r > 8, w > 2 * r, h > 2 * r else { return nil }
        let bx = w / 2 - r, by = h / 2 - r
        let bw = 2 * r, bh = 2 * r

        // 1. 道路二值化（兼容基础底图 1 与扩展主干道 9）
        var mask = [UInt8](repeating: 0, count: bw * bh)
        var roadPixels = 0
        for j in 0..<bh {
            let src = (by + j) * w + bx
            let dst = j * bw
            for i in 0..<bw {
                let c = idx[src + i]
                if c == MapGeo.PX_ROAD || c == 9 {
                    mask[dst + i] = 1
                    roadPixels += 1
                }
            }
        }
        guard roadPixels > bw * bh / 800 else { return nil }

        // 2. 距离变换（道路宽度 → 主干/次干/支路分级）
        let dist = chamfer(mask, bw, bh)

        // 3. 降采样（块内有路即路，保证窄支路不被抽断）
        let sw = (bw + step - 1) / step, sh = (bh + step - 1) / step
        var small = [UInt8](repeating: 0, count: sw * sh)
        for j in 0..<bh {
            let src = j * bw, sy = j / step
            for i in 0..<bw where mask[src + i] == 1 { small[sy * sw + i / step] = 1 }
        }

        // 4. Zhang-Suen 细化成 1 px 骨架
        let skel = thin(small, sw, sh)

        // 5. 骨架追踪成折线（0.16.2.260：minPts=2 保留交叉口桥接段，消除路口 4~8m 断洞）
        let raw = trace(skel, sw, sh, minPts: 2)
        guard !raw.isEmpty else { return nil }

        // 6. 转平面米坐标 + 精简 DP（0.16.2.259：下限 20m→8m 保留高密城区交叉口短支路与匝道，不打洞）
        let px = Double(step) * mpp
        let x0 = originX + Double(bx) * mpp
        let y0 = originY - Double(by) * mpp
        let simpTol = includeMinorRoads ? 2.4 : 3.2
        var lines: [RoadLine] = []
        lines.reserveCapacity(raw.count)
        for path in raw {
            var pts: [Double] = []
            pts.reserveCapacity(path.count * 2)
            var wsum = 0.0, wn = 0
            var lastX = Int.min, lastY = Int.min
            for k in path {
                let sx = k % sw, sy = k / sw
                if sx == lastX && sy == lastY { continue }
                lastX = sx; lastY = sy
                pts.append(x0 + Double(sx) * px)
                pts.append(y0 - Double(sy) * px)
                let mx = sx * step, my = sy * step
                if mx < bw && my < bh {
                    wsum += Double(dist[my * bw + mx]); wn += 1
                }
            }
            guard pts.count >= 4 else { continue }
            let simp = simplify(pts, tol: simpTol)
            var totalLen = 0.0
            var pi = 0
            while pi + 3 < simp.count {
                totalLen += hypot(simp[pi + 2] - simp[pi], simp[pi + 3] - simp[pi + 1])
                pi += 2
            }
            guard totalLen >= 8.0 else { continue }
            let width = wn > 0 ? (wsum / Double(wn)) * 2.0 * mpp : 0
            lines.append(RoadLine(pts: simp, width: width))
        }
        guard lines.count >= 3 else { return nil }

        // 7. 分级（1=主干/高架，2=次干，3=支路）
        let widths = lines.map { $0.width }.sorted()
        let mid = widths[widths.count / 2]
        let hiCut = mid * 1.28, loCut = mid * 0.80
        var feats: [MapGeo.Feature] = []
        feats.reserveCapacity(lines.count + 64)
        var points = 0
        for l in lines {
            let cls: Int
            if l.width >= hiCut { cls = 1 }
            else if l.width >= loCut { cls = 2 }
            else if includeMinorRoads { cls = 3 }
            else { continue }
            feats.append(MapGeo.Feature(cls: cls, poly: false, pts: l.pts))
            points += l.pts.count / 2
        }
        if feats.count < 3 {
            feats = lines.map { MapGeo.Feature(cls: $0.width >= mid ? 1 : 2, poly: false, pts: $0.pts) }
            points = feats.reduce(0) { $0 + $1.pts.count / 2 }
        }

        // 8. 水系与公园矢量多边形提取（4× 降采样 8m/px 网格半边轮廓追踪，耗时 <20ms）
        if includePolys {
            let waterPolys = extractRegionPolys(idx: idx, w: w, h: h, bx: bx, by: by, bw: bw, bh: bh,
                                                x0: x0, y0: y0, mpp: mpp, targetCls: MapGeo.CLS_WATER,
                                                match: { $0 == MapGeo.PX_WATER })
            let parkPolys = extractRegionPolys(idx: idx, w: w, h: h, bx: bx, by: by, bw: bw, bh: bh,
                                               x0: x0, y0: y0, mpp: mpp, targetCls: MapGeo.CLS_PARK,
                                               match: { $0 == MapGeo.PX_PARK || $0 == 6 || $0 == 7 })
            feats.append(contentsOf: waterPolys)
            feats.append(contentsOf: parkPolys)
        }

        let cx = originX + Double(w) * mpp / 2
        let cy = originY - Double(h) * mpp / 2
        let effHalf = Double(r) * mpp
        let data = MapGeo.encodeChunk(frameId: frameId, cx: cx, cy: cy, half: effHalf,
                                      feats: feats, maxBytes: maxBytes, maxFeat: maxFeat)
        guard data.count > 24 else { return nil }
        return Output(data: data, lines: feats.count, points: points)
    }

    /// 1 轮 Chaikin 切角平滑：消除 4m 骨架折角锯齿，保留起止端点对齐交叉口
    private static func chaikinSmooth(_ pts: [Double]) -> [Double] {
        let n = pts.count / 2
        guard n >= 3 else { return pts }
        var out: [Double] = []
        out.reserveCapacity(n * 4)
        out.append(pts[0]); out.append(pts[1])
        for i in 0..<(n - 1) {
            let ax = pts[2 * i], ay = pts[2 * i + 1]
            let bx = pts[2 * i + 2], by = pts[2 * i + 3]
            if i > 0 {
                out.append(ax * 0.75 + bx * 0.25)
                out.append(ay * 0.75 + by * 0.25)
            }
            if i + 1 < n - 1 {
                out.append(ax * 0.25 + bx * 0.75)
                out.append(ay * 0.25 + by * 0.75)
            }
        }
        out.append(pts[2 * (n - 1)]); out.append(pts[2 * (n - 1) + 1])
        return out
    }

    /// 从分类栅格中提取水系/绿地外轮廓矢量多边形（8m/px 粗网格 + 半边闭合环追踪 + DP 简化）
    private static func extractRegionPolys(idx: [UInt8], w: Int, h: Int,
                                           bx: Int, by: Int, bw: Int, bh: Int,
                                           x0: Double, y0: Double, mpp: Double,
                                           targetCls: Int, match: (UInt8) -> Bool) -> [MapGeo.Feature] {
        let ds = 4
        let gw = bw / ds, gh = bh / ds
        guard gw >= 8, gh >= 8 else { return [] }
        let cellM = Double(ds) * mpp
        var grid = [UInt8](repeating: 0, count: gw * gh)
        for gy in 0..<gh {
            let sy0 = by + gy * ds
            for gx in 0..<gw {
                let sx0 = bx + gx * ds
                var hits = 0
                for dy in 0..<ds {
                    let row = (sy0 + dy) * w + sx0
                    for dx in 0..<ds where match(idx[row + dx]) { hits += 1 }
                }
                if hits >= 6 { grid[gy * gw + gx] = 1 }
            }
        }
        var visited = [UInt8](repeating: 0, count: gw * gh)
        var queue = [Int]()
        queue.reserveCapacity(1024)
        var out: [MapGeo.Feature] = []
        let dirDx = [1, 0, -1, 0], dirDy = [0, 1, 0, -1]

        for start in 0..<(gw * gh) where grid[start] == 1 && visited[start] == 0 {
            queue.removeAll(keepingCapacity: true)
            queue.append(start); visited[start] = 1
            var head = 0
            while head < queue.count {
                let p = queue[head]; head += 1
                let px = p % gw, py = p / gw
                if px > 0 && grid[p - 1] == 1 && visited[p - 1] == 0 { visited[p - 1] = 1; queue.append(p - 1) }
                if px + 1 < gw && grid[p + 1] == 1 && visited[p + 1] == 0 { visited[p + 1] = 1; queue.append(p + 1) }
                if py > 0 && grid[p - gw] == 1 && visited[p - gw] == 0 { visited[p - gw] = 1; queue.append(p - gw) }
                if py + 1 < gh && grid[p + gw] == 1 && visited[p + gw] == 0 { visited[p + gw] = 1; queue.append(p + gw) }
            }
            guard queue.count >= 6 else { continue }
            // 收集连通域外边界网格有向边，追踪最大外环
            var compSet = Set<Int>(minimumCapacity: queue.count)
            for p in queue { compSet.insert(p) }
            var adj: [Int: [Int]] = [:]
            let strideV = gw + 1
            func addEdge(_ u: Int, _ v: Int) { adj[u, default: []].append(v) }
            for p in queue {
                let px = p % gw, py = p / gw
                if py == 0 || !compSet.contains(p - gw) { addEdge(py * strideV + px, py * strideV + px + 1) }
                if px + 1 == gw || !compSet.contains(p + 1) { addEdge(py * strideV + px + 1, (py + 1) * strideV + px + 1) }
                if py + 1 == gh || !compSet.contains(p + gw) { addEdge((py + 1) * strideV + px + 1, (py + 1) * strideV + px) }
                if px == 0 || !compSet.contains(p - 1) { addEdge((py + 1) * strideV + px, py * strideV + px) }
            }
            var bestRing: [Int] = []
            var usedEdges = Set<Int64>()
            for (u0, nexts) in adj {
                for v0 in nexts {
                    let ek0 = (Int64(u0) << 24) | Int64(v0)
                    if usedEdges.contains(ek0) { continue }
                    var ring = [u0]
                    var u = u0, v = v0
                    var prevDir = 0
                    for d in 0..<4 {
                        if (v % strideV) - (u % strideV) == dirDx[d] && (v / strideV) - (u / strideV) == dirDy[d] { prevDir = d; break }
                    }
                    var guardSteps = 0
                    while guardSteps < 2048 {
                        guardSteps += 1
                        usedEdges.insert((Int64(u) << 24) | Int64(v))
                        if v == u0 { break }
                        ring.append(v)
                        guard let cands = adj[v], !cands.isEmpty else { break }
                        var chosen = -1
                        // 优先右转保持外轮廓最大环
                        for turn in [1, 0, 3, 2] {
                            let nd = (prevDir + turn) & 3
                            let nx = (v % strideV) + dirDx[nd], ny = (v / strideV) + dirDy[nd]
                            let nv = ny * strideV + nx
                            if cands.contains(nv) && !usedEdges.contains((Int64(v) << 24) | Int64(nv)) {
                                chosen = nv; prevDir = nd; break
                            }
                        }
                        if chosen < 0 { break }
                        u = v; v = chosen
                    }
                    if ring.count > bestRing.count { bestRing = ring }
                }
            }
            guard bestRing.count >= 4 else { continue }
            var pts: [Double] = []
            pts.reserveCapacity(bestRing.count * 2 + 2)
            for v in bestRing {
                pts.append(x0 + Double(v % strideV) * cellM)
                pts.append(y0 - Double(v / strideV) * cellM)
            }
            pts.append(pts[0]); pts.append(pts[1])
            let simp = simplify(pts, tol: 7.5)
            if simp.count >= 8 {
                // 去掉末尾重复闭合点，固件 mapFillPoly/vec3dDrawPoly 自动首尾闭合
                let trimmed = Array(simp.dropLast(2))
                if trimmed.count >= 6 {
                    out.append(MapGeo.Feature(cls: targetCls, poly: true, pts: trimmed))
                }
            }
            if out.count >= 28 { break }
        }
        return out
    }

    // MARK: - 距离变换（chamfer 3-4，只用来量宽度，不需要精确欧氏距离）

    private static func chamfer(_ mask: [UInt8], _ w: Int, _ h: Int) -> [Float] {
        let INF: Float = 1e6
        var d = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) where mask[i] != 0 { d[i] = INF }
        for y in 0..<h {
            let row = y * w
            for x in 0..<w {
                let k = row + x
                if d[k] == 0 { continue }
                var best = d[k]
                if x > 0 { best = min(best, d[k - 1] + 1) }
                if y > 0 {
                    best = min(best, d[k - w] + 1)
                    if x > 0 { best = min(best, d[k - w - 1] + 1.414) }
                    if x < w - 1 { best = min(best, d[k - w + 1] + 1.414) }
                }
                d[k] = best
            }
        }
        for y in stride(from: h - 1, through: 0, by: -1) {
            let row = y * w
            for x in stride(from: w - 1, through: 0, by: -1) {
                let k = row + x
                if d[k] == 0 { continue }
                var best = d[k]
                if x < w - 1 { best = min(best, d[k + 1] + 1) }
                if y < h - 1 {
                    best = min(best, d[k + w] + 1)
                    if x < w - 1 { best = min(best, d[k + w + 1] + 1.414) }
                    if x > 0 { best = min(best, d[k + w - 1] + 1.414) }
                }
                d[k] = best
            }
        }
        return d
    }

    // MARK: - Zhang-Suen 细化

    private static func thin(_ src: [UInt8], _ w: Int, _ h: Int) -> [UInt8] {
        var img = src
        guard w > 2, h > 2 else { return img }
        var round = 0
        while round < 24 {
            round += 1
            var removed = 0
            for phase in 0..<2 {
                var kill: [Int] = []
                kill.reserveCapacity(512)
                img.withUnsafeBufferPointer { p in
                    for y in 1..<(h - 1) {
                        let row = y * w
                        for x in 1..<(w - 1) {
                            let k = row + x
                            if p[k] == 0 { continue }
                            let p2 = p[k - w], p3 = p[k - w + 1], p4 = p[k + 1], p5 = p[k + w + 1]
                            let p6 = p[k + w], p7 = p[k + w - 1], p8 = p[k - 1], p9 = p[k - w - 1]
                            let nb = Int(p2) + Int(p3) + Int(p4) + Int(p5)
                                   + Int(p6) + Int(p7) + Int(p8) + Int(p9)
                            if nb < 2 || nb > 6 { continue }
                            var trans = 0
                            if p2 == 0 && p3 == 1 { trans += 1 }
                            if p3 == 0 && p4 == 1 { trans += 1 }
                            if p4 == 0 && p5 == 1 { trans += 1 }
                            if p5 == 0 && p6 == 1 { trans += 1 }
                            if p6 == 0 && p7 == 1 { trans += 1 }
                            if p7 == 0 && p8 == 1 { trans += 1 }
                            if p8 == 0 && p9 == 1 { trans += 1 }
                            if p9 == 0 && p2 == 1 { trans += 1 }
                            if trans != 1 { continue }
                            if phase == 0 {
                                if p2 * p4 * p6 != 0 || p4 * p6 * p8 != 0 { continue }
                            } else {
                                if p2 * p4 * p8 != 0 || p2 * p6 * p8 != 0 { continue }
                            }
                            kill.append(k)
                        }
                    }
                }
                if kill.isEmpty { continue }
                removed += kill.count
                for k in kill { img[k] = 0 }
            }
            if removed == 0 { break }
        }
        return img
    }

    // MARK: - 骨架追踪（8 邻接，交叉点处断开成独立折线）

    private static let nb8: [(Int, Int)] = [(-1,-1),(0,-1),(1,-1),(1,0),(1,1),(0,1),(-1,1),(-1,0)]

    private static func neighbours(_ k: Int, _ w: Int, _ h: Int, _ pts: Set<Int>, _ out: inout [Int]) {
        out.removeAll(keepingCapacity: true)
        let x = k % w, y = k / w
        for (dx, dy) in nb8 {
            let nx = x + dx, ny = y + dy
            if nx < 0 || ny < 0 || nx >= w || ny >= h { continue }
            let q = ny * w + nx
            if pts.contains(q) { out.append(q) }
        }
    }

    private static func edgeKey(_ a: Int, _ b: Int) -> Int {
        a < b ? (a << 20) | b : (b << 20) | a
    }

    private static func trace(_ skel: [UInt8], _ w: Int, _ h: Int, minPts: Int) -> [[Int]] {
        var pts = Set<Int>()
        pts.reserveCapacity(4096)
        for k in 0..<(w * h) where skel[k] != 0 { pts.insert(k) }
        guard pts.count > 8 else { return [] }

        var shelf = [Int]()
        var degree = [Int: Int]()
        degree.reserveCapacity(pts.count)
        for k in pts {
            neighbours(k, w, h, pts, &shelf)
            degree[k] = shelf.count
        }
        // 端点（1 邻居）和交叉点（>=3 邻居）是折线的起止
        let nodes = Set(degree.filter { $0.value != 2 }.keys)
        var used = Set<Int>()
        used.reserveCapacity(pts.count * 2)
        var lines: [[Int]] = []
        var path = [Int]()

        for s in nodes {
            neighbours(s, w, h, pts, &shelf)
            let seeds = shelf                     // 拷贝一份：循环体里会复用 shelf
            for f in seeds {
                let e0 = edgeKey(s, f)
                if used.contains(e0) { continue }
                path.removeAll(keepingCapacity: true)
                path.append(s); path.append(f)
                used.insert(e0)
                var prev = s, cur = f
                while path.count < 4096 {
                    if nodes.contains(cur) { break }
                    neighbours(cur, w, h, pts, &shelf)
                    var nextQ = -1
                    for q in shelf where q != prev {
                        if used.contains(edgeKey(cur, q)) { continue }
                        // 防止在 2x2 块里原地打转
                        if path.count >= 3 && path[path.count - 2] == q { continue }
                        nextQ = q; break
                    }
                    if nextQ < 0 { break }
                    used.insert(edgeKey(cur, nextQ))
                    path.append(nextQ)
                    prev = cur; cur = nextQ
                }
                if path.count >= minPts { lines.append(path) }
            }
        }

        // 没有端点也没有交叉点的纯环：兜底成一条闭合折线
        var covered = Set<Int>()
        for l in lines { covered.formUnion(l) }
        var rest = pts.subtracting(covered)
        while !rest.isEmpty {
            guard let s = rest.first else { break }
            path.removeAll(keepingCapacity: true)
            path.append(s)
            var prev = -1, cur = s
            while path.count < 4096 {
                neighbours(cur, w, h, pts, &shelf)
                var nextQ = -1
                for q in shelf where q != prev && !path.contains(q) { nextQ = q; break }
                if nextQ < 0 { break }
                path.append(nextQ); prev = cur; cur = nextQ
                if nextQ == s { break }
            }
            rest.subtract(path)
            if path.count >= minPts { lines.append(path) }
        }
        return lines
    }

    // MARK: - 简化（骨架是 4 连通台阶，先把台阶压平再交给打包器）

    /// 道格拉斯-普克。骨架每条线最多几百点，用显式栈避免递归爆栈。
    private static func simplify(_ pts: [Double], tol: Double) -> [Double] {
        let n = pts.count / 2
        guard n > 2 else { return pts }
        var keep = [Bool](repeating: false, count: n)
        keep[0] = true; keep[n - 1] = true
        var stack: [(Int, Int)] = [(0, n - 1)]
        while let range = stack.popLast() {
            let a = range.0, b = range.1
            if b - a < 2 { continue }
            let ax = pts[2 * a], ay = pts[2 * a + 1]
            let bx = pts[2 * b], by = pts[2 * b + 1]
            let dx = bx - ax, dy = by - ay
            let len = (dx * dx + dy * dy).squareRoot()
            var bestD = -1.0, bestI = -1
            for i in (a + 1)..<b {
                let px = pts[2 * i], py = pts[2 * i + 1]
                let d: Double
                if len < 1e-9 { d = ((px - ax) * (px - ax) + (py - ay) * (py - ay)).squareRoot() }
                else { d = abs(dy * (px - ax) - dx * (py - ay)) / len }
                if d > bestD { bestD = d; bestI = i }
            }
            if bestD > tol, bestI > 0 {
                keep[bestI] = true
                stack.append((a, bestI))
                stack.append((bestI, b))
            }
        }
        var out: [Double] = []
        out.reserveCapacity(n * 2)
        for i in 0..<n where keep[i] {
            out.append(pts[2 * i]); out.append(pts[2 * i + 1])
        }
        return out
    }
}
