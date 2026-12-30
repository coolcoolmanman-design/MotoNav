import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// 0.16.2.241：海外样式 16「昼夜通透」/ 17「VICE 通透」/ 19「立体城市3D」四级容错全球矢量 3D 建筑提取器（Google / Apple 源与锁屏后台统一生效）：
/// 1A) 首选 OpenFreeMap z14 MVT（Cloudflare CDN，6s 超时 / 45s 冷却，真实建筑多边形 + `render_height`）；
/// 1B) 独立二线 VersaTiles z14 MVT（`tiles.versatiles.org` 直连瓦片免 TileJSON，Shortbread `buildings` 图层含真实 `height`）；
/// 2)  自动兜底高速 Overpass API（`z.overpass-api.de` / `overpass-api.de` / `maps.mail.ru` 独立集群，已移除持续 504 的 `kumi.systems`，单环 `±650m` ~1.4s 出楼）；
/// 3)  终极兜底 Google Static Maps `zoom=17` `landscape.man_made` + `Bld3DEncoder` 矢量化（有 Key 时 Google/Apple 底图源均可使用）。
/// 所有通道统一经 `12×12` 空间均匀分层打包成 `'B3D1'`（约 14–25 KB，走 bulk type 1 秒传），并按粗网格缓存结果供跨样式/跨源瞬切复用。
enum OverseasMvtBuildings {
    struct FetchResult {
        let output: Bld3DEncoder.Output?
        let source: String
        let error: String
    }

    private static let tileZoom = 14
    private static let tileJsonURL = URL(string: "https://tiles.openfreemap.org/planet")!
    private static let versatilesTemplate = "https://tiles.versatiles.org/tiles/osm/{z}/{x}/{y}"
    private static let overpassEndpoints = [
        "https://z.overpass-api.de/api/interpreter",
        "https://overpass-api.de/api/interpreter",
        "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
    ]

    private static let lock = NSLock()
    private static var cachedTemplate: String?
    private static var cachedTemplateAt = Date.distantPast
    private static var ofmCooldownUntil = Date.distantPast
    private static var vtCooldownUntil = Date.distantPast
    private static var memTiles: [String: Data] = [:]
    private static var memOrder: [String] = []
    private static var memOverpass: [String: Data] = [:]
    private static var memB3d: [String: (output: Bld3DEncoder.Output, source: String)] = [:]
    private static var memVecGround: [String: (data: Data, features: Int, source: String)] = [:]

    private static var diskDir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("ofm_mvt_v1", isDirectory: true)
    }()

    static func cacheBytes() -> Int64 {
        let files = FileManager.default.enumerator(at: diskDir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        var bytes: Int64 = 0
        while let url = files?.nextObject() as? URL {
            if let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true {
                bytes += Int64(v.fileSize ?? 0)
            }
        }
        return bytes
    }

    @discardableResult
    static func clearCache() -> Int64 {
        let freed = cacheBytes()
        lock.lock()
        memTiles.removeAll()
        memOrder.removeAll()
        memOverpass.removeAll()
        memB3d.removeAll()
        memVecGround.removeAll()
        ofmCooldownUntil = .distantPast
        vtCooldownUntil = .distantPast
        lock.unlock()
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: diskDir, includingPropertiesForKeys: nil) {
            for item in items { try? fm.removeItem(at: item) }
        }
        return freed
    }

    struct BuildingPoly {
        let vertsQ: [(x: Int16, y: Int16)]   // 逆时针世界坐标 (East, North)，相对 (ox, oy)，单位 0.25m
        let heightM: UInt8
        let cxM: Double
        let cyM: Double
        let areaM2: Double
    }

    /// 四级容错拉取海外真实 3D 建筑：OpenFreeMap MVT → VersaTiles MVT → Overpass API → Google Static（可选）。
    static func fetch(frame f: MapGeo.Frame, cx: Double, cy: Double, half: Double = 1200.0,
                      googleKey: String = "",
                      maxBuildings: Int = 760, maxVertices: Int = 6800,
                      shouldCancel: @escaping () -> Bool) -> FetchResult {
        // 0) 同坐标系相邻 250m 内跨样式（16/17/19）或跨源（Google/Apple）直接复用已打包好的 B3D1
        let memKey = "\(f.id)_\(Int((cx / 250.0).rounded()))_\(Int((cy / 250.0).rounded()))"
        let cachedB3d: (output: Bld3DEncoder.Output, source: String)? = {
            lock.lock(); defer { lock.unlock() }
            return memB3d[memKey]
        }()
        if let hit = cachedB3d {
            return FetchResult(output: hit.output, source: hit.source, error: "")
        }

        func cacheAndReturn(_ out: Bld3DEncoder.Output, source: String) -> FetchResult {
            lock.lock()
            if memB3d.count > 16 { memB3d.removeAll() }
            memB3d[memKey] = (out, source)
            lock.unlock()
            return FetchResult(output: out, source: source, error: "")
        }

        var errors: [String] = []

        // 0.16.2.248：Tier 1A (OpenFreeMap) 与 Tier 1B (VersaTiles) 并发竞速，谁先返回有效 3D 建筑就立刻采用，
        // 彻底避免 OFM 慢/超时时白等 6s 才去试 VersaTiles，出楼速度提升 2~3 倍！
        let skipOfm: Bool = {
            lock.lock(); defer { lock.unlock() }
            return Date() < ofmCooldownUntil
        }()
        let skipVt: Bool = {
            lock.lock(); defer { lock.unlock() }
            return Date() < vtCooldownUntil
        }()
        if !skipOfm || !skipVt {
            let raceLock = NSLock()
            let raceSem = DispatchSemaphore(value: 0)
            var winner: (output: Bld3DEncoder.Output, source: String)?
            var raceErrors: [String] = []
            var pending = (!skipOfm ? 1 : 0) + (!skipVt ? 1 : 0)
            var doneCount = 0
            let raceCancelled = { () -> Bool in
                if shouldCancel() { return true }
                raceLock.lock(); defer { raceLock.unlock() }
                return winner != nil
            }
            func finishBranch(_ res: FetchResult, tag: String) {
                raceLock.lock()
                if winner == nil, let out = res.output {
                    winner = (out, res.source)
                    raceLock.unlock()
                    raceSem.signal()
                    return
                }
                if !res.error.isEmpty { raceErrors.append("\(tag):\(res.error)") }
                doneCount += 1
                let allDone = doneCount >= pending
                raceLock.unlock()
                if allDone { raceSem.signal() }
            }
            if !skipOfm {
                DispatchQueue.global(qos: .userInitiated).async {
                    let r = fetchFromOpenFreeMap(frame: f, cx: cx, cy: cy, half: half,
                                                 maxBuildings: maxBuildings, maxVertices: maxVertices,
                                                 shouldCancel: raceCancelled)
                    finishBranch(r, tag: "OFM")
                }
            }
            if !skipVt {
                DispatchQueue.global(qos: .userInitiated).async {
                    let r = fetchFromVersaTiles(frame: f, cx: cx, cy: cy, half: half,
                                                maxBuildings: maxBuildings, maxVertices: maxVertices,
                                                shouldCancel: raceCancelled)
                    finishBranch(r, tag: "VT")
                }
            }
            _ = raceSem.wait(timeout: .now() + 5.5)
            raceLock.lock()
            let w = winner
            let errs = raceErrors
            raceLock.unlock()
            if let w { return cacheAndReturn(w.output, source: w.source) }
            if shouldCancel() { return FetchResult(output: nil, source: "", error: "已取消") }
            errors.append(contentsOf: errs)
        } else {
            errors.append("MVT:冷却中")
        }

        // Tier 2：高速单环 Overpass API（z.overpass-api.de / overpass-api.de / maps.mail.ru，±650m ~1.4s）
        let ovp = fetchFromOverpass(frame: f, cx: cx, cy: cy, half: min(half, 650.0),
                                    maxBuildings: maxBuildings, maxVertices: maxVertices,
                                    shouldCancel: shouldCancel)
        if let out = ovp.output { return cacheAndReturn(out, source: "Overpass") }
        if shouldCancel() { return FetchResult(output: nil, source: "", error: "已取消") }
        if !ovp.error.isEmpty { errors.append("OVP:\(ovp.error)") }

        // Tier 3：Google Static Maps zoom=17 landscape.man_made + Bld3DEncoder 街坊细分兜底
        if !googleKey.isEmpty {
            let g = fetchFromGoogleFallback(frame: f, cx: cx, cy: cy, half: half,
                                            apiKey: googleKey, shouldCancel: shouldCancel)
            if let out = g.output { return cacheAndReturn(out, source: "Google") }
            if !g.error.isEmpty { errors.append("Google:\(g.error)") }
        }

        return FetchResult(output: nil, source: "", error: errors.joined(separator: " / "))
    }

    // MARK: - 0.16.2.257：海外全矢量地面提取（复用同一批 OpenFreeMap / VersaTiles z14 MVT 瓦片，零额外请求！）

    struct VectorGroundResult {
        let data: Data?
        let features: Int
        let source: String
        let error: String
    }

    /// 直接从 OpenFreeMap / VersaTiles z14 MVT 瓦片解析道路（transportation/streets）、水系（water）与公园绿地（park/landcover/landuse），
    /// 经 DP 精简并打包为标准固件矢量块（bulk type 1），15–32 KB 极速秒传、圆屏满帧丝滑且缩放无损。
    static func fetchVectorGround(frame f: MapGeo.Frame, cx: Double, cy: Double, half: Double = 1100.0,
                                  includePolys: Bool, includeMinorRoads: Bool,
                                  maxBytes: Int = 34_000, maxFeat: Int = 680,
                                  gcjShift: Bool = false,
                                  shouldCancel: @escaping () -> Bool) -> VectorGroundResult {
        let modeTag = "\(includePolys ? 1 : 0)\(includeMinorRoads ? 1 : 0)\(gcjShift ? 1 : 0)"
        let memKey = "\(f.id)_\(modeTag)_\(Int((cx / 250.0).rounded()))_\(Int((cy / 250.0).rounded()))"
        let hit: (data: Data, features: Int, source: String)? = {
            lock.lock(); defer { lock.unlock() }
            return memVecGround[memKey]
        }()
        if let hit {
            return VectorGroundResult(data: hit.data, features: hit.features, source: hit.source, error: "")
        }

        // 0.16.2.260：国内模式（gcjShift=true）先将 GCJ-02 中心转回 WGS-84 再定位 z14 瓦片，解析后再平移回 GCJ-02（误差 <0.3m）
        var dLatWgs = 0.0, dLngWgs = 0.0
        if gcjShift {
            let cLat = f.lat(cy), cLng = f.lng(cx)
            let wgs = MapGeo.gcjToWgs(cLat, cLng)
            dLatWgs = wgs.lat - cLat
            dLngWgs = wgs.lng - cLng
        }
        let latMin = f.lat(cy - half) + dLatWgs, latMax = f.lat(cy + half) + dLatWgs
        let lngMin = f.lng(cx - half) + dLngWgs, lngMax = f.lng(cx + half) + dLngWgs
        let z = tileZoom
        let tx0 = tileX(lng: lngMin, z: z), tx1 = tileX(lng: lngMax, z: z)
        let ty0 = tileY(lat: latMax, z: z), ty1 = tileY(lat: latMin, z: z)
        guard tx0 <= tx1, ty0 <= ty1, (tx1 - tx0 + 1) * (ty1 - ty0 + 1) <= 9 else {
            return VectorGroundResult(data: nil, features: 0, source: "", error: "瓦片范围异常")
        }
        let coords = makeCoords(tx0: tx0, tx1: tx1, ty0: ty0, ty1: ty1)

        func runSource(template: String, prefix: String, name: String) -> VectorGroundResult {
            var tileDatas = [Data?](repeating: nil, count: coords.count)
            var lastErr = ""
            let dLock = NSLock()
            let grp = DispatchGroup()
            for (i, c) in coords.enumerated() {
                grp.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { grp.leave() }
                    if shouldCancel() { return }
                    let r = fetchTile(template: template, cachePrefix: prefix, z: z, x: c.x, y: c.y, shouldCancel: shouldCancel)
                    dLock.lock()
                    tileDatas[i] = r.data
                    if r.data == nil && !r.error.isEmpty { lastErr = r.error }
                    dLock.unlock()
                }
            }
            grp.wait()
            if shouldCancel() { return VectorGroundResult(data: nil, features: 0, source: name, error: "已取消") }
            var feats: [MapGeo.Feature] = []
            feats.reserveCapacity(1200)
            var got = 0
            for (i, dOpt) in tileDatas.enumerated() {
                guard let d = dOpt else { continue }
                got += 1
                parseGroundLayers(data: d, z: z, tx: coords[i].x, ty: coords[i].y,
                                  frame: f, cx: cx, cy: cy, half: half,
                                  includePolys: includePolys, includeMinorRoads: includeMinorRoads,
                                  gcjShift: gcjShift,
                                  into: &feats)
            }
            if got == 0 {
                return VectorGroundResult(data: nil, features: 0, source: name, error: lastErr.isEmpty ? "瓦片下载失败" : lastErr)
            }
            let roadCount = feats.reduce(0) { $0 + ($1.poly ? 0 : 1) }
            guard roadCount >= 2 else {
                return VectorGroundResult(data: nil, features: 0, source: name, error: "矢量路网为空")
            }
            let packed = MapGeo.encodeChunk(frameId: f.id, cx: cx, cy: cy, half: half,
                                            feats: feats, maxBytes: maxBytes, maxFeat: maxFeat)
            guard packed.count > 24 else {
                return VectorGroundResult(data: nil, features: 0, source: name, error: "矢量打包为空")
            }
            return VectorGroundResult(data: packed, features: feats.count, source: name, error: "")
        }

        let skipOfm: Bool = { lock.lock(); defer { lock.unlock() }; return Date() < ofmCooldownUntil }()
        let skipVt: Bool  = { lock.lock(); defer { lock.unlock() }; return Date() < vtCooldownUntil }()
        guard !skipOfm || !skipVt else {
            return VectorGroundResult(data: nil, features: 0, source: "", error: "MVT冷却中")
        }

        let raceLock = NSLock()
        let sem = DispatchSemaphore(value: 0)
        var winner: VectorGroundResult?
        var errs: [String] = []
        let pending = (!skipOfm ? 1 : 0) + (!skipVt ? 1 : 0)
        var done = 0

        func finish(_ r: VectorGroundResult, tag: String) {
            raceLock.lock()
            if winner == nil, r.data != nil {
                winner = r
                raceLock.unlock()
                sem.signal()
                return
            }
            if !r.error.isEmpty { errs.append("\(tag):\(r.error)") }
            done += 1
            let allDone = done >= pending
            raceLock.unlock()
            if allDone { sem.signal() }
        }

        if !skipOfm {
            DispatchQueue.global(qos: .userInitiated).async {
                let tmpl = resolveTemplate(shouldCancel: shouldCancel)
                guard let t = tmpl.template else {
                    finish(VectorGroundResult(data: nil, features: 0, source: "OpenFreeMap", error: tmpl.error), tag: "OFM")
                    return
                }
                finish(runSource(template: t, prefix: "ofm", name: "OpenFreeMap"), tag: "OFM")
            }
        }
        if !skipVt {
            DispatchQueue.global(qos: .userInitiated).async {
                finish(runSource(template: versatilesTemplate, prefix: "vt", name: "VersaTiles"), tag: "VT")
            }
        }
        _ = sem.wait(timeout: .now() + 5.5)
        raceLock.lock()
        let w = winner
        let errJoin = errs.joined(separator: " / ")
        raceLock.unlock()

        if let w, let d = w.data {
            lock.lock()
            if memVecGround.count > 24 { memVecGround.removeAll() }
            memVecGround[memKey] = (d, w.features, w.source)
            lock.unlock()
            return w
        }
        return VectorGroundResult(data: nil, features: 0, source: "", error: errJoin.isEmpty ? "超时" : errJoin)
    }

    private static func parseGroundLayers(data: Data, z: Int, tx: Int, ty: Int,
                                          frame f: MapGeo.Frame, cx: Double, cy: Double, half: Double,
                                          includePolys: Bool, includeMinorRoads: Bool,
                                          gcjShift: Bool,
                                          into out: inout [MapGeo.Feature]) {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            let totalLen = rawBuf.count
            var i = 0
            while i < totalLen {
                guard let (key, nextI) = readVarint(base, i, totalLen) else { break }
                i = nextI
                let tag = key >> 3, wt = key & 7
                if tag == 3 && wt == 2 {
                    guard let (len, s) = readVarint(base, i, totalLen) else { break }
                    let e = s + Int(len)
                    guard e <= totalLen else { break }
                    parseGroundLayer(base, s, e, z: z, tx: tx, ty: ty, frame: f, cx: cx, cy: cy, half: half,
                                     includePolys: includePolys, includeMinorRoads: includeMinorRoads,
                                     gcjShift: gcjShift, into: &out)
                    i = e
                } else {
                    guard let skipped = skipField(base, i, totalLen, wt: wt) else { break }
                    i = skipped
                }
            }
        }
    }

    private static func parseGroundLayer(_ buf: UnsafePointer<UInt8>, _ start: Int, _ end: Int,
                                         z: Int, tx: Int, ty: Int,
                                         frame f: MapGeo.Frame, cx: Double, cy: Double, half: Double,
                                         includePolys: Bool, includeMinorRoads: Bool,
                                         gcjShift: Bool,
                                         into out: inout [MapGeo.Feature]) {
        var name = ""
        var extent = 4096.0
        var keys: [String] = []
        var vals: [MvtVal] = []
        var featureRanges: [(Int, Int)] = []

        var i = start
        while i < end {
            guard let (key, nextI) = readVarint(buf, i, end) else { return }
            i = nextI
            let tag = key >> 3, wt = key & 7
            switch (tag, wt) {
            case (1, 2):
                guard let (ln, s) = readVarint(buf, i, end), s + Int(ln) <= end else { return }
                name = String(decoding: UnsafeBufferPointer(start: buf + s, count: Int(ln)), as: UTF8.self)
                i = s + Int(ln)
            case (5, 0):
                guard let (v, ni) = readVarint(buf, i, end) else { return }
                if v > 0 { extent = Double(v) }
                i = ni
            case (3, 2):
                guard let (ln, s) = readVarint(buf, i, end), s + Int(ln) <= end else { return }
                keys.append(String(decoding: UnsafeBufferPointer(start: buf + s, count: Int(ln)), as: UTF8.self))
                i = s + Int(ln)
            case (4, 2):
                guard let (ln, s) = readVarint(buf, i, end), s + Int(ln) <= end else { return }
                vals.append(parseValue(buf, s, s + Int(ln)))
                i = s + Int(ln)
            case (2, 2):
                guard let (ln, s) = readVarint(buf, i, end), s + Int(ln) <= end else { return }
                featureRanges.append((s, s + Int(ln)))
                i = s + Int(ln)
            default:
                guard let skipped = skipField(buf, i, end, wt: wt) else { return }
                i = skipped
            }
        }
        guard !featureRanges.isEmpty else { return }

        let isRoadLayer = (name == "transportation" || name == "streets")
        let isWaterLayer = includePolys && (name == "water" || name == "water_polygons" || name == "ocean")
        let isParkLayer = includePolys && (name == "park" || name == "landcover" || name == "landuse" || name == "land")
        guard isRoadLayer || isWaterLayer || isParkLayer else { return }

        let kClass = keys.firstIndex(of: "class") ?? keys.firstIndex(of: "kind")
        let kSub = keys.firstIndex(of: "subclass")

        let nTiles = Double(1 << z)
        let lngLeft = Double(tx) / nTiles * 360.0 - 180.0
        let lngRight = Double(tx + 1) / nTiles * 360.0 - 180.0
        let latTop = tileYToLat(Double(ty), n: nTiles)
        let latBot = tileYToLat(Double(ty + 1), n: nTiles)
        var dLatGcj = 0.0, dLngGcj = 0.0
        if gcjShift {
            let midLat = (latTop + latBot) * 0.5, midLng = (lngLeft + lngRight) * 0.5
            let g = MapGeo.wgsToGcj(midLat, midLng)
            dLatGcj = g.lat - midLat
            dLngGcj = g.lng - midLng
        }
        let xLeftM = f.x(lngLeft + dLngGcj), xRightM = f.x(lngRight + dLngGcj)
        let yTopM = f.y(latTop + dLatGcj), yBotM = f.y(latBot + dLatGcj)
        let sxM = (xRightM - xLeftM) / extent
        let syM = (yBotM - yTopM) / extent
        let bound = half + 180.0

        var ringTile: [(Int, Int)] = []
        ringTile.reserveCapacity(64)

        for (fs, fe) in featureRanges {
            var fi = fs
            var gtype: UInt64 = 0
            var tagsRange: (Int, Int)?
            var geomRange: (Int, Int)?
            while fi < fe {
                guard let (key, ni) = readVarint(buf, fi, fe) else { break }
                fi = ni
                let tag = key >> 3, wt = key & 7
                if tag == 3 && wt == 0 {
                    guard let (v, n2) = readVarint(buf, fi, fe) else { break }
                    gtype = v; fi = n2
                } else if tag == 2 && wt == 2 {
                    guard let (ln, s) = readVarint(buf, fi, fe), s + Int(ln) <= fe else { break }
                    tagsRange = (s, s + Int(ln)); fi = s + Int(ln)
                } else if tag == 4 && wt == 2 {
                    guard let (ln, s) = readVarint(buf, fi, fe), s + Int(ln) <= fe else { break }
                    geomRange = (s, s + Int(ln)); fi = s + Int(ln)
                } else {
                    guard let sk = skipField(buf, fi, fe, wt: wt) else { break }
                    fi = sk
                }
            }
            guard let gRange = geomRange else { continue }
            if isRoadLayer && gtype != 2 { continue }
            if (isWaterLayer || isParkLayer) && gtype != 3 { continue }

            var clsStr = ""
            var subStr = ""
            if let tRange = tagsRange {
                var tp = tRange.0
                while tp < tRange.1 {
                    guard let (kIdxU, p1) = readVarint(buf, tp, tRange.1),
                          let (vIdxU, p2) = readVarint(buf, p1, tRange.1) else { break }
                    tp = p2
                    let kIdx = Int(kIdxU), vIdx = Int(vIdxU)
                    guard vIdx < vals.count else { continue }
                    if kIdx == kClass, case .string(let s) = vals[vIdx] { clsStr = s }
                    else if kIdx == kSub, case .string(let s) = vals[vIdx] { subStr = s }
                }
            }

            let featCls: Int
            let isPoly: Bool
            if isRoadLayer {
                isPoly = false
                switch clsStr {
                case "motorway", "trunk", "motorway_link", "trunk_link":
                    featCls = 1
                case "primary", "primary_link":
                    featCls = 2
                case "secondary", "tertiary", "secondary_link", "tertiary_link":
                    featCls = 3
                case "minor", "residential", "unclassified", "living_street", "street", "street_limited", "service":
                    guard includeMinorRoads else { continue }
                    featCls = 4
                default:
                    continue
                }
            } else if isWaterLayer {
                isPoly = true
                featCls = MapGeo.CLS_WATER
            } else {
                isPoly = true
                if name == "park" {
                    featCls = MapGeo.CLS_PARK
                } else {
                    let k = clsStr.isEmpty ? subStr : clsStr
                    switch k {
                    case "park", "wood", "forest", "grass", "meadow", "garden", "recreation_ground", "cemetery", "pitch", "golf_course", "scrub":
                        featCls = MapGeo.CLS_PARK
                    default:
                        continue
                    }
                }
            }

            var gp = gRange.0
            var curX = 0, curY = 0
            ringTile.removeAll(keepingCapacity: true)

            func flushGeom() {
                defer { ringTile.removeAll(keepingCapacity: true) }
                let m = ringTile.count
                guard m >= (isPoly ? 3 : 2) else { return }
                if isPoly {
                    var tileArea2: Int64 = 0
                    for k in 0..<m {
                        let kn = (k + 1 == m) ? 0 : k + 1
                        tileArea2 += Int64(ringTile[k].0) * Int64(ringTile[kn].1) - Int64(ringTile[kn].0) * Int64(ringTile[k].1)
                    }
                    guard tileArea2 > 0 else { return }
                }
                var pts: [Double] = []
                pts.reserveCapacity(m * 2)
                var minX = Double.greatestFiniteMagnitude, maxX = -Double.greatestFiniteMagnitude
                var minY = Double.greatestFiniteMagnitude, maxY = -Double.greatestFiniteMagnitude
                for pt in ringTile {
                    let wx = xLeftM + Double(pt.0) * sxM
                    let wy = yTopM + Double(pt.1) * syM
                    if wx < minX { minX = wx }; if wx > maxX { maxX = wx }
                    if wy < minY { minY = wy }; if wy > maxY { maxY = wy }
                    pts.append(wx); pts.append(wy)
                }
                if maxX < cx - bound || minX > cx + bound || maxY < cy - bound || minY > cy + bound { return }
                if isPoly {
                    if (maxX - minX) < 18.0 && (maxY - minY) < 18.0 { return }
                    let simp = simplifyGroundPts(pts, tol: 6.5)
                    guard simp.count >= 6 else { return }
                    out.append(MapGeo.Feature(cls: featCls, poly: true, pts: simp))
                } else {
                    if featCls >= 3 && (maxX - minX) < 16.0 && (maxY - minY) < 16.0 { return }
                    let simp = simplifyGroundPts(pts, tol: featCls <= 2 ? 3.0 : 4.0)
                    guard simp.count >= 4 else { return }
                    out.append(MapGeo.Feature(cls: featCls, poly: false, pts: simp))
                }
            }

            while gp < gRange.1 {
                guard let (cmdInt, p1) = readVarint(buf, gp, gRange.1) else { break }
                gp = p1
                let cmd = cmdInt & 7
                let cnt = Int(cmdInt >> 3)
                if cmd == 1 {
                    if !ringTile.isEmpty { flushGeom() }
                    for _ in 0..<cnt {
                        guard let (dxU, p2) = readVarint(buf, gp, gRange.1),
                              let (dyU, p3) = readVarint(buf, p2, gRange.1) else { gp = gRange.1; break }
                        gp = p3
                        curX += zigzagDecode(dxU); curY += zigzagDecode(dyU)
                        ringTile.append((curX, curY))
                    }
                } else if cmd == 2 {
                    for _ in 0..<cnt {
                        guard let (dxU, p2) = readVarint(buf, gp, gRange.1),
                              let (dyU, p3) = readVarint(buf, p2, gRange.1) else { gp = gRange.1; break }
                        gp = p3
                        curX += zigzagDecode(dxU); curY += zigzagDecode(dyU)
                        ringTile.append((curX, curY))
                    }
                } else if cmd == 7 {
                    flushGeom()
                } else {
                    break
                }
            }
            if !ringTile.isEmpty { flushGeom() }
        }
    }

    /// 0.16.2.258：MVT 地面折线/多边形轻量 DP 精简，消除过密顶点确保圆屏矢量满帧
    private static func simplifyGroundPts(_ pts: [Double], tol: Double) -> [Double] {
        let n = pts.count / 2
        guard n > 2 else { return pts }
        var keep = [Bool](repeating: false, count: n)
        keep[0] = true; keep[n - 1] = true
        var stack: [(Int, Int)] = [(0, n - 1)]
        while let (a, b) = stack.popLast() {
            if b - a < 2 { continue }
            let ax = pts[2 * a], ay = pts[2 * a + 1]
            let bx = pts[2 * b], by = pts[2 * b + 1]
            let dx = bx - ax, dy = by - ay
            let len = (dx * dx + dy * dy).squareRoot()
            var bestD = -1.0, bestI = -1
            for i in (a + 1)..<b {
                let px = pts[2 * i], py = pts[2 * i + 1]
                let d = len < 1e-9 ? hypot(px - ax, py - ay) : abs(dy * (px - ax) - dx * (py - ay)) / len
                if d > bestD { bestD = d; bestI = i }
            }
            if bestD > tol, bestI > 0 {
                keep[bestI] = true
                stack.append((a, bestI))
                stack.append((bestI, b))
            }
        }
        var res: [Double] = []
        res.reserveCapacity(n * 2)
        for i in 0..<n where keep[i] {
            res.append(pts[2 * i]); res.append(pts[2 * i + 1])
        }
        return res
    }

    // MARK: - Tier 1：OpenFreeMap z14 MVT

    private static func fetchFromOpenFreeMap(frame f: MapGeo.Frame, cx: Double, cy: Double, half: Double,
                                             maxBuildings: Int, maxVertices: Int,
                                             shouldCancel: @escaping () -> Bool) -> FetchResult {
        let latMin = f.lat(cy - half), latMax = f.lat(cy + half)
        let lngMin = f.lng(cx - half), lngMax = f.lng(cx + half)
        let z = tileZoom
        let tx0 = tileX(lng: lngMin, z: z), tx1 = tileX(lng: lngMax, z: z)
        let ty0 = tileY(lat: latMax, z: z), ty1 = tileY(lat: latMin, z: z)
        guard tx0 <= tx1, ty0 <= ty1, (tx1 - tx0 + 1) * (ty1 - ty0 + 1) <= 9 else {
            return FetchResult(output: nil, source: "OpenFreeMap", error: "瓦片范围异常")
        }

        let tmplRes = resolveTemplate(shouldCancel: shouldCancel)
        guard let template = tmplRes.template else {
            if !shouldCancel() {
                lock.lock(); ofmCooldownUntil = Date().addingTimeInterval(45); lock.unlock()
            }
            return FetchResult(output: nil, source: "OpenFreeMap", error: tmplRes.error)
        }
        return fetchMvtGrid(template: template, cachePrefix: "ofm", sourceName: "OpenFreeMap",
                            coords: makeCoords(tx0: tx0, tx1: tx1, ty0: ty0, ty1: ty1),
                            frame: f, cx: cx, cy: cy, half: half,
                            maxBuildings: maxBuildings, maxVertices: maxVertices,
                            onAllFailed: {
                                lock.lock(); ofmCooldownUntil = Date().addingTimeInterval(45); lock.unlock()
                            },
                            shouldCancel: shouldCancel)
    }

    // MARK: - Tier 1B：VersaTiles z14 MVT（独立全球 CDN，免 TileJSON 直取）

    private static func fetchFromVersaTiles(frame f: MapGeo.Frame, cx: Double, cy: Double, half: Double,
                                            maxBuildings: Int, maxVertices: Int,
                                            shouldCancel: @escaping () -> Bool) -> FetchResult {
        let latMin = f.lat(cy - half), latMax = f.lat(cy + half)
        let lngMin = f.lng(cx - half), lngMax = f.lng(cx + half)
        let z = tileZoom
        let tx0 = tileX(lng: lngMin, z: z), tx1 = tileX(lng: lngMax, z: z)
        let ty0 = tileY(lat: latMax, z: z), ty1 = tileY(lat: latMin, z: z)
        guard tx0 <= tx1, ty0 <= ty1, (tx1 - tx0 + 1) * (ty1 - ty0 + 1) <= 9 else {
            return FetchResult(output: nil, source: "VersaTiles", error: "瓦片范围异常")
        }
        return fetchMvtGrid(template: versatilesTemplate, cachePrefix: "vt", sourceName: "VersaTiles",
                            coords: makeCoords(tx0: tx0, tx1: tx1, ty0: ty0, ty1: ty1),
                            frame: f, cx: cx, cy: cy, half: half,
                            maxBuildings: maxBuildings, maxVertices: maxVertices,
                            onAllFailed: {
                                lock.lock(); vtCooldownUntil = Date().addingTimeInterval(45); lock.unlock()
                            },
                            shouldCancel: shouldCancel)
    }

    private static func makeCoords(tx0: Int, tx1: Int, ty0: Int, ty1: Int) -> [(x: Int, y: Int)] {
        var coords: [(x: Int, y: Int)] = []
        for ty in ty0...ty1 { for tx in tx0...tx1 { coords.append((tx, ty)) } }
        return coords
    }

    private static func fetchMvtGrid(template: String, cachePrefix: String, sourceName: String,
                                     coords: [(x: Int, y: Int)],
                                     frame f: MapGeo.Frame, cx: Double, cy: Double, half: Double,
                                     maxBuildings: Int, maxVertices: Int,
                                     onAllFailed: () -> Void,
                                     shouldCancel: @escaping () -> Bool) -> FetchResult {
        let z = tileZoom
        if shouldCancel() { return FetchResult(output: nil, source: sourceName, error: "已取消") }

        var tileDatas = [Data?](repeating: nil, count: coords.count)
        var lastErr = ""
        let dataLock = NSLock()
        let group = DispatchGroup()
        for (i, c) in coords.enumerated() {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                if shouldCancel() { return }
                let r = fetchTile(template: template, cachePrefix: cachePrefix, z: z, x: c.x, y: c.y, shouldCancel: shouldCancel)
                dataLock.lock()
                tileDatas[i] = r.data
                if r.data == nil && !r.error.isEmpty { lastErr = r.error }
                dataLock.unlock()
            }
        }
        group.wait()
        if shouldCancel() { return FetchResult(output: nil, source: sourceName, error: "已取消") }

        let ox = Int(cx.rounded()), oy = Int(cy.rounded())
        var all: [BuildingPoly] = []
        all.reserveCapacity(2048)
        var gotTiles = 0
        for (i, dataOpt) in tileDatas.enumerated() {
            guard let data = dataOpt else { continue }
            gotTiles += 1
            if shouldCancel() { return FetchResult(output: nil, source: sourceName, error: "已取消") }
            let c = coords[i]
            parseBuildingLayer(data: data, z: z, tx: c.x, ty: c.y,
                               frame: f, ox: ox, oy: oy, half: half, into: &all)
        }
        if gotTiles == 0 {
            onAllFailed()
            return FetchResult(output: nil, source: sourceName, error: lastErr.isEmpty ? "瓦片下载失败" : lastErr)
        }
        guard !all.isEmpty,
              let out = encodeStratified(buildings: all, frameId: f.id, ox: ox, oy: oy, half: half,
                                         maxBuildings: maxBuildings, maxVertices: maxVertices) else {
            return FetchResult(output: nil, source: sourceName, error: "本区域0栋建筑")
        }
        return FetchResult(output: out, source: sourceName, error: "")
    }

    // MARK: - Tier 2：Overpass API（真实建筑多边形 + height / building:levels）

    private static func fetchFromOverpass(frame f: MapGeo.Frame, cx: Double, cy: Double, half: Double,
                                          maxBuildings: Int, maxVertices: Int,
                                          shouldCancel: @escaping () -> Bool) -> FetchResult {
        let latS = f.lat(cy - half), latN = f.lat(cy + half)
        let lngW = f.lng(cx - half), lngE = f.lng(cx + half)
        let ox = Int(cx.rounded()), oy = Int(cy.rounded())

        let cacheLat = (((latS + latN) * 0.5) / 0.004).rounded() * 0.004
        let cacheLng = (((lngW + lngE) * 0.5) / 0.004).rounded() * 0.004
        let cacheKey = String(format: "ovp2_%.3f_%.3f", cacheLat, cacheLng)
        let cachedData: Data? = {
            lock.lock()
            let m = memOverpass[cacheKey]
            lock.unlock()
            if let m { return m }
            let url = diskDir.appendingPathComponent("\(cacheKey).json")
            if let d = try? Data(contentsOf: url), d.count > 64 {
                lock.lock(); memOverpass[cacheKey] = d; lock.unlock()
                return d
            }
            return nil
        }()

        let jsonData: Data
        if let cachedData {
            jsonData = cachedData
        } else {
            // 0.16.2.241：单环 ±650m 高速查询（面积仅为旧双环 ±950m 的 1/3，避免高峰 504 且全覆盖视野内 3D 建筑）
            let query = String(
                format: "[out:json][timeout:8];way[\"building\"](%.5f,%.5f,%.5f,%.5f);out tags geom 680;",
                latS, lngW, latN, lngE
            )
            let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
            let body = "data=\(encoded)".data(using: .utf8)
            var fetched: Data?
            var lastErr = ""
            for ep in overpassEndpoints {
                if shouldCancel() { return FetchResult(output: nil, source: "Overpass", error: "已取消") }
                guard let url = URL(string: ep) else { continue }
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.timeoutInterval = 5.5
                req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
                req.setValue("MotoNav/0.16.2 (iOS)", forHTTPHeaderField: "User-Agent")
                req.httpBody = body
                let r = fetchSync(req, shouldCancel: shouldCancel, timeout: 5.5)
                if let d = r.data, d.count > 64 {
                    fetched = d
                    break
                }
                lastErr = r.error
            }
            guard let fetched else {
                return FetchResult(output: nil, source: "Overpass", error: lastErr.isEmpty ? "超时" : lastErr)
            }
            jsonData = fetched
            lock.lock()
            if memOverpass.count > 16 { memOverpass.removeAll() }
            memOverpass[cacheKey] = fetched
            lock.unlock()
            try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
            try? fetched.write(to: diskDir.appendingPathComponent("\(cacheKey).json"), options: .atomic)
        }

        let polys = parseOverpassBuildings(data: jsonData, frame: f, ox: ox, oy: oy, half: half + 60.0)
        guard !polys.isEmpty,
              let out = encodeStratified(buildings: polys, frameId: f.id, ox: ox, oy: oy, half: half,
                                         maxBuildings: maxBuildings, maxVertices: maxVertices) else {
            return FetchResult(output: nil, source: "Overpass", error: "解析0栋建筑")
        }
        return FetchResult(output: out, source: "Overpass", error: "")
    }

    /// 解析 Overpass JSON `way["building"]` 几何与高度标签（同时供单元测试调用）。
    static func parseOverpassBuildings(data: Data, frame f: MapGeo.Frame, ox: Int, oy: Int, half: Double) -> [BuildingPoly] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let elements = root["elements"] as? [[String: Any]] else { return [] }
        var out: [BuildingPoly] = []
        out.reserveCapacity(elements.count)

        for el in elements {
            guard let geom = el["geometry"] as? [[String: Any]], geom.count >= 3 else { continue }
            var pts: [(x: Double, y: Double)] = []
            pts.reserveCapacity(geom.count)
            var minX = Double.greatestFiniteMagnitude, maxX = -Double.greatestFiniteMagnitude
            var minY = Double.greatestFiniteMagnitude, maxY = -Double.greatestFiniteMagnitude
            for g in geom {
                guard let lat = g["lat"] as? Double, let lon = g["lon"] as? Double else { continue }
                let wx = f.x(lon) - Double(ox)
                let wy = f.y(lat) - Double(oy)
                if wx < minX { minX = wx }; if wx > maxX { maxX = wx }
                if wy < minY { minY = wy }; if wy > maxY { maxY = wy }
                pts.append((wx, wy))
            }
            if pts.count >= 2, hypot(pts.first!.x - pts.last!.x, pts.first!.y - pts.last!.y) < 0.25 {
                pts.removeLast()
            }
            guard pts.count >= 3 else { continue }
            let cxM = (minX + maxX) * 0.5, cyM = (minY + maxY) * 0.5
            guard abs(cxM) <= half && abs(cyM) <= half else { continue }
            let spanX = maxX - minX, spanY = maxY - minY
            guard (spanX >= 4.0 || spanY >= 4.0), spanX <= 145.0, spanY <= 145.0 else { continue }

            var area2 = 0.0
            for k in 0..<pts.count {
                let kn = (k + 1 == pts.count) ? 0 : k + 1
                area2 += pts[k].x * pts[kn].y - pts[kn].x * pts[k].y
            }
            let areaM2 = abs(area2) * 0.5
            guard areaM2 >= 36.0 else { continue }

            // 提取真实楼高（height → building:levels*3.5 → 占地与空间哈希兜底）
            let tags = el["tags"] as? [String: Any]
            var rawH = 0.0
            if let hs = tags?["height"] as? String {
                rawH = parseLeadingNumber(hs)
            } else if let hn = tags?["height"] as? Double {
                rawH = hn
            }
            if rawH <= 0.5 {
                if let ls = tags?["building:levels"] as? String {
                    let lv = parseLeadingNumber(ls)
                    if lv > 0 { rawH = lv * 3.5 }
                } else if let ln = tags?["building:levels"] as? Double, ln > 0 {
                    rawH = ln * 3.5
                }
            }
            if rawH <= 0.5 {
                let hx = Int(floor((Double(ox) + cxM) / 12.0))
                let hy = Int(floor((Double(oy) + cyM) / 12.0))
                var hsh = UInt32(bitPattern: Int32(truncatingIfNeeded: hx &* 73856093 ^ hy &* 19349663))
                hsh ^= hsh >> 13; hsh &*= 0x5bd1e995; hsh ^= hsh >> 15
                rawH = areaM2 >= 650 ? Double(24 + Int(hsh % 18)) : (areaM2 >= 220 ? Double(14 + Int(hsh % 12)) : Double(8 + Int(hsh % 8)))
            }
            let hByte = mapHeightByte(rawH)

            var poly = pts
            if poly.count > 14 {
                for eps in [0.9, 1.5, 2.4, 3.6, 5.2] {
                    let s = Bld3DEncoder.simplifyClosedPolygon(poly, epsilon: eps)
                    if s.count >= 4 && s.count <= 14 { poly = s; break }
                }
                if poly.count > 14 {
                    poly = [(minX, minY), (maxX, minY), (maxX, maxY), (minX, maxY)]
                }
            }

            if let b = makeBuildingPoly(poly: poly, heightM: hByte, cxM: cxM, cyM: cyM, areaM2: areaM2) {
                out.append(b)
            }
        }
        return out
    }

    // MARK: - Tier 3：Google Static zoom=17 landscape.man_made 兜底（修复 landscape.man_made.building 无效问题）

    private static func fetchFromGoogleFallback(frame f: MapGeo.Frame, cx: Double, cy: Double, half: Double,
                                                apiKey: String, shouldCancel: @escaping () -> Bool) -> FetchResult {
        let lat = f.lat(cy), lng = f.lng(cx)
        let cosLat = max(0.2, cos(lat * .pi / 180.0))
        let z = 17
        let tileM = (156543.03392 * cosLat / Double(1 << z)) * 640.0
        let halfTile = tileM * 0.5
        let spanHalf = min(half, tileM)   // 2×2 覆盖 ~1240m×1240m（zoom=17 渲染清晰独立建筑，2.1m/px）
        let n = 600
        let mpp = (spanHalf * 2.0) / Double(n)
        let offsets: [(dx: Double, dy: Double)] = [
            (-halfTile,  halfTile), ( halfTile,  halfTile),
            (-halfTile, -halfTile), ( halfTile, -halfTile),
        ]
        var mask = [UInt8](repeating: 0, count: n * n)
        var marks = 0
        var lastErr = ""
        var gotImgs = 0
        let mLock = NSLock()
        let group = DispatchGroup()
        for off in offsets {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                if shouldCancel() { return }
                let tLat = lat + off.dy / 111_320.0
                let tLng = lng + off.dx / (111_320.0 * cosLat)
                var comp = URLComponents(string: "https://maps.googleapis.com/maps/api/staticmap")!
                // Google Static Maps API v2 仅支持 `landscape.man_made`（不支持 `.building` 子类）
                comp.queryItems = [
                    .init(name: "center", value: "\(tLat),\(tLng)"),
                    .init(name: "zoom", value: "\(z)"),
                    .init(name: "size", value: "640x640"),
                    .init(name: "scale", value: "1"),
                    .init(name: "maptype", value: "roadmap"),
                    .init(name: "style", value: "feature:all|visibility:off"),
                    .init(name: "style", value: "feature:landscape|element:geometry|visibility:on|color:0xe8e8e8"),
                    .init(name: "style", value: "feature:poi|element:geometry|visibility:on|color:0xe8e8e8"),
                    .init(name: "style", value: "feature:water|element:geometry|visibility:on|color:0xe8e8e8"),
                    .init(name: "style", value: "feature:landscape.man_made|element:geometry.fill|visibility:on|color:0xff00ff"),
                    .init(name: "style", value: "feature:landscape.man_made|element:geometry.stroke|visibility:on|color:0xe8e8e8|weight:1"),
                    .init(name: "style", value: "feature:road|element:geometry|visibility:on|color:0xe8e8e8"),
                    .init(name: "key", value: apiKey),
                ]
                guard let url = comp.url else { return }
                var req = URLRequest(url: url); req.timeoutInterval = 8
                let r = fetchSync(req, shouldCancel: shouldCancel, timeout: 8)
                guard let d = r.data, let img = decodeRGBA(d) else {
                    if !r.error.isEmpty { mLock.lock(); lastErr = r.error; mLock.unlock() }
                    return
                }
                let leftM = off.dx - halfTile, topM = off.dy + halfTile
                let gx0 = max(0, Int(floor((leftM + spanHalf) / mpp)))
                let gx1 = min(n - 1, Int(ceil((leftM + tileM + spanHalf) / mpp)))
                let gy0 = max(0, Int(floor((spanHalf - topM) / mpp)))
                let gy1 = min(n - 1, Int(ceil((spanHalf - (topM - tileM)) / mpp)))
                guard gx0 <= gx1, gy0 <= gy1 else { return }
                var localHits: [Int] = []
                for gy in gy0...gy1 {
                    let wn = spanHalf - (Double(gy) + 0.5) * mpp
                    let fy = (topM - wn) / tileM
                    if fy < 0 || fy >= 1 { continue }
                    let sy = min(img.h - 1, max(0, Int(fy * Double(img.h)))) * img.w
                    for gx in gx0...gx1 {
                        let we = (Double(gx) + 0.5) * mpp - spanHalf
                        let fx = (we - leftM) / tileM
                        if fx < 0 || fx >= 1 { continue }
                        let sx = min(img.w - 1, max(0, Int(fx * Double(img.w))))
                        let p = img.pixels[sy + sx]
                        let rr = Int((p >> 16) & 255), gg = Int((p >> 8) & 255), bb = Int(p & 255)
                        if rr >= 170 && bb >= 170 && gg <= 110 && (rr - gg) >= 60 {
                            localHits.append(gy * n + gx)
                        }
                    }
                }
                mLock.lock()
                gotImgs += 1
                for idx in localHits { mask[idx] = 4 }
                marks += localHits.count
                mLock.unlock()
            }
        }
        group.wait()
        if gotImgs == 0 {
            return FetchResult(output: nil, source: "Google", error: lastErr.isEmpty ? "取图失败" : lastErr)
        }
        guard marks >= 20, !shouldCancel() else {
            return FetchResult(output: nil, source: "Google", error: "无建筑像素")
        }
        let x0 = Int((cx - spanHalf).rounded()), y0 = Int((cy + spanHalf).rounded())
        guard let out = Bld3DEncoder.build(frameId: f.id, idx: mask, w: n, h: n, x0: x0, y0: y0, mpp: mpp) else {
            return FetchResult(output: nil, source: "Google", error: "矢量化0栋")
        }
        return FetchResult(output: out, source: "Google", error: "")
    }

    // MARK: - 纯 Swift MVT Protobuf 解析（仅解 building 图层，零外部依赖）

    static func parseBuildingLayer(data: Data, z: Int, tx: Int, ty: Int,
                                   frame f: MapGeo.Frame, ox: Int, oy: Int, half: Double,
                                   into out: inout [BuildingPoly]) {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            let totalLen = rawBuf.count
            var i = 0
            while i < totalLen {
                guard let (key, nextI) = readVarint(base, i, totalLen) else { break }
                i = nextI
                let tag = key >> 3, wt = key & 7
                if tag == 3 && wt == 2 {
                    guard let (len, s) = readVarint(base, i, totalLen) else { break }
                    let e = s + Int(len)
                    guard e <= totalLen else { break }
                    parseLayer(base, s, e, z: z, tx: tx, ty: ty, frame: f, ox: ox, oy: oy, half: half, into: &out)
                    i = e
                } else {
                    guard let skipped = skipField(base, i, totalLen, wt: wt) else { break }
                    i = skipped
                }
            }
        }
    }

    private enum MvtVal {
        case none
        case string(String)
        case number(Double)
        case bool(Bool)
    }

    private static func parseLayer(_ buf: UnsafePointer<UInt8>, _ start: Int, _ end: Int,
                                   z: Int, tx: Int, ty: Int,
                                   frame f: MapGeo.Frame, ox: Int, oy: Int, half: Double,
                                   into out: inout [BuildingPoly]) {
        var name = ""
        var extent = 4096.0
        var keys: [String] = []
        var vals: [MvtVal] = []
        var featureRanges: [(Int, Int)] = []

        var i = start
        while i < end {
            guard let (key, nextI) = readVarint(buf, i, end) else { return }
            i = nextI
            let tag = key >> 3, wt = key & 7
            switch (tag, wt) {
            case (1, 2):
                guard let (ln, s) = readVarint(buf, i, end), s + Int(ln) <= end else { return }
                name = String(decoding: UnsafeBufferPointer(start: buf + s, count: Int(ln)), as: UTF8.self)
                i = s + Int(ln)
            case (5, 0):
                guard let (v, ni) = readVarint(buf, i, end) else { return }
                if v > 0 { extent = Double(v) }
                i = ni
            case (3, 2):
                guard let (ln, s) = readVarint(buf, i, end), s + Int(ln) <= end else { return }
                keys.append(String(decoding: UnsafeBufferPointer(start: buf + s, count: Int(ln)), as: UTF8.self))
                i = s + Int(ln)
            case (4, 2):
                guard let (ln, s) = readVarint(buf, i, end), s + Int(ln) <= end else { return }
                vals.append(parseValue(buf, s, s + Int(ln)))
                i = s + Int(ln)
            case (2, 2):
                guard let (ln, s) = readVarint(buf, i, end), s + Int(ln) <= end else { return }
                featureRanges.append((s, s + Int(ln)))
                i = s + Int(ln)
            default:
                guard let skipped = skipField(buf, i, end, wt: wt) else { return }
                i = skipped
            }
        }
        guard name == "building" || name == "buildings", !featureRanges.isEmpty else { return }

        let kRenderHeight = keys.firstIndex(of: "render_height")
        let kHeight = keys.firstIndex(of: "height")
        let kHide3d = keys.firstIndex(of: "hide_3d")

        let nTiles = Double(1 << z)
        let lngLeft = Double(tx) / nTiles * 360.0 - 180.0
        let lngRight = Double(tx + 1) / nTiles * 360.0 - 180.0
        let latTop = tileYToLat(Double(ty), n: nTiles)
        let latBot = tileYToLat(Double(ty + 1), n: nTiles)
        var dLatGcj = 0.0, dLngGcj = 0.0
        if gcjShift {
            let midLat = (latTop + latBot) * 0.5, midLng = (lngLeft + lngRight) * 0.5
            let g = MapGeo.wgsToGcj(midLat, midLng)
            dLatGcj = g.lat - midLat
            dLngGcj = g.lng - midLng
        }
        let xLeftM = f.x(lngLeft + dLngGcj), xRightM = f.x(lngRight + dLngGcj)
        let yTopM = f.y(latTop + dLatGcj), yBotM = f.y(latBot + dLatGcj)
        let sxM = (xRightM - xLeftM) / extent
        let syM = (yBotM - yTopM) / extent
        let bound = half + 40.0

        var ringTile: [(Int, Int)] = []
        ringTile.reserveCapacity(64)

        for (fs, fe) in featureRanges {
            var fi = fs
            var gtype: UInt64 = 0
            var tagsRange: (Int, Int)?
            var geomRange: (Int, Int)?
            while fi < fe {
                guard let (key, ni) = readVarint(buf, fi, fe) else { break }
                fi = ni
                let tag = key >> 3, wt = key & 7
                if tag == 3 && wt == 0 {
                    guard let (v, n2) = readVarint(buf, fi, fe) else { break }
                    gtype = v; fi = n2
                } else if tag == 2 && wt == 2 {
                    guard let (ln, s) = readVarint(buf, fi, fe), s + Int(ln) <= fe else { break }
                    tagsRange = (s, s + Int(ln)); fi = s + Int(ln)
                } else if tag == 4 && wt == 2 {
                    guard let (ln, s) = readVarint(buf, fi, fe), s + Int(ln) <= fe else { break }
                    geomRange = (s, s + Int(ln)); fi = s + Int(ln)
                } else {
                    guard let sk = skipField(buf, fi, fe, wt: wt) else { break }
                    fi = sk
                }
            }
            guard gtype == 3, let gRange = geomRange else { continue }

            var rawH = 10.0
            var hasH = false
            var hide3d = false
            if let tRange = tagsRange {
                var tp = tRange.0
                while tp < tRange.1 {
                    guard let (kIdxU, p1) = readVarint(buf, tp, tRange.1),
                          let (vIdxU, p2) = readVarint(buf, p1, tRange.1) else { break }
                    tp = p2
                    let kIdx = Int(kIdxU), vIdx = Int(vIdxU)
                    guard vIdx < vals.count else { continue }
                    if kIdx == kHide3d, case .bool(true) = vals[vIdx] { hide3d = true; break }
                    if kIdx == kRenderHeight, case .number(let n) = vals[vIdx] { rawH = n; hasH = true }
                    else if !hasH && kIdx == kHeight, case .number(let n) = vals[vIdx] { rawH = n; hasH = true }
                }
            }
            if hide3d || rawH <= 0.5 { continue }

            let hByte = mapHeightByte(rawH)
            var gp = gRange.0
            var curX = 0, curY = 0
            ringTile.removeAll(keepingCapacity: true)

            func flushRing() {
                defer { ringTile.removeAll(keepingCapacity: true) }
                let m = ringTile.count
                guard m >= 3 else { return }
                var tileArea2: Int64 = 0
                for k in 0..<m {
                    let kn = (k + 1 == m) ? 0 : k + 1
                    tileArea2 += Int64(ringTile[k].0) * Int64(ringTile[kn].1) - Int64(ringTile[kn].0) * Int64(ringTile[k].1)
                }
                guard tileArea2 > 0 else { return }

                var worldPts: [(x: Double, y: Double)] = []
                worldPts.reserveCapacity(m)
                var minX = Double.greatestFiniteMagnitude, maxX = -Double.greatestFiniteMagnitude
                var minY = Double.greatestFiniteMagnitude, maxY = -Double.greatestFiniteMagnitude
                for pt in ringTile {
                    let wx = (xLeftM + Double(pt.0) * sxM) - Double(ox)
                    let wy = (yTopM + Double(pt.1) * syM) - Double(oy)
                    if wx < minX { minX = wx }; if wx > maxX { maxX = wx }
                    if wy < minY { minY = wy }; if wy > maxY { maxY = wy }
                    worldPts.append((wx, wy))
                }
                let cxM = (minX + maxX) * 0.5, cyM = (minY + maxY) * 0.5
                guard abs(cxM) <= bound && abs(cyM) <= bound else { return }
                let spanX = maxX - minX, spanY = maxY - minY
                guard (spanX >= 4.0 || spanY >= 4.0), spanX <= 145.0, spanY <= 145.0 else { return }

                var worldArea2 = 0.0
                for k in 0..<worldPts.count {
                    let kn = (k + 1 == worldPts.count) ? 0 : k + 1
                    worldArea2 += worldPts[k].x * worldPts[kn].y - worldPts[kn].x * worldPts[k].y
                }
                let areaM2 = abs(worldArea2) * 0.5
                guard areaM2 >= 36.0 else { return }

                var poly = worldPts
                if poly.count > 14 {
                    for eps in [0.9, 1.5, 2.4, 3.6, 5.2] {
                        let s = Bld3DEncoder.simplifyClosedPolygon(poly, epsilon: eps)
                        if s.count >= 4 && s.count <= 14 { poly = s; break }
                    }
                    if poly.count > 14 {
                        poly = [(minX, minY), (maxX, minY), (maxX, maxY), (minX, maxY)]
                    }
                }
                if let b = makeBuildingPoly(poly: poly, heightM: hByte, cxM: cxM, cyM: cyM, areaM2: areaM2) {
                    out.append(b)
                }
            }

            while gp < gRange.1 {
                guard let (cmdInt, p1) = readVarint(buf, gp, gRange.1) else { break }
                gp = p1
                let cmd = cmdInt & 7
                let cnt = Int(cmdInt >> 3)
                if cmd == 1 {
                    if !ringTile.isEmpty { flushRing() }
                    for _ in 0..<cnt {
                        guard let (dxU, p2) = readVarint(buf, gp, gRange.1),
                              let (dyU, p3) = readVarint(buf, p2, gRange.1) else { gp = gRange.1; break }
                        gp = p3
                        curX += zigzagDecode(dxU); curY += zigzagDecode(dyU)
                        ringTile.append((curX, curY))
                    }
                } else if cmd == 2 {
                    for _ in 0..<cnt {
                        guard let (dxU, p2) = readVarint(buf, gp, gRange.1),
                              let (dyU, p3) = readVarint(buf, p2, gRange.1) else { gp = gRange.1; break }
                        gp = p3
                        curX += zigzagDecode(dxU); curY += zigzagDecode(dyU)
                        ringTile.append((curX, curY))
                    }
                } else if cmd == 7 {
                    flushRing()
                } else {
                    break
                }
            }
            if !ringTile.isEmpty { flushRing() }
        }
    }

    // MARK: - 12×12 空间均匀分层筛选 + B3D1 打包

    static func encodeStratified(buildings: [BuildingPoly], frameId: Int, ox: Int, oy: Int,
                                 half: Double = 1200.0, maxBuildings: Int = 760, maxVertices: Int = 6800) -> Bld3DEncoder.Output? {
        guard !buildings.isEmpty else { return nil }
        let gridN = 12
        let cellSpan = (half * 2.0) / Double(gridN)
        var cells = [[BuildingPoly]](repeating: [], count: gridN * gridN)

        var seen = Set<Int64>()
        seen.reserveCapacity(min(buildings.count, 8192))

        for b in buildings {
            let kx = Int64(floor(b.cxM / 4.0))
            let ky = Int64(floor(b.cyM / 4.0))
            let key = (kx & 0xFFFF_FFFF) << 32 | (ky & 0xFFFF_FFFF)
            if !seen.insert(key).inserted { continue }

            let gx = min(gridN - 1, max(0, Int(floor((b.cxM + half) / cellSpan))))
            let gy = min(gridN - 1, max(0, Int(floor((b.cyM + half) / cellSpan))))
            cells[gy * gridN + gx].append(b)
        }

        for c in 0..<cells.count where cells[c].count > 1 {
            cells[c].sort { a, b in
                let sa = sqrt(a.areaM2) * (1.0 + Double(a.heightM) / 16.0)
                let sb = sqrt(b.areaM2) * (1.0 + Double(b.heightM) / 16.0)
                return sa > sb
            }
        }

        let cellOrder = (0..<(gridN * gridN)).sorted { a, b in
            let ax = Double(a % gridN) - Double(gridN - 1) * 0.5
            let ay = Double(a / gridN) - Double(gridN - 1) * 0.5
            let bx = Double(b % gridN) - Double(gridN - 1) * 0.5
            let by = Double(b / gridN) - Double(gridN - 1) * 0.5
            return (ax * ax + ay * ay) < (bx * bx + by * by)
        }

        var selected: [BuildingPoly] = []
        selected.reserveCapacity(min(maxBuildings, buildings.count))
        var totalVerts = 0
        var cursors = [Int](repeating: 0, count: gridN * gridN)
        var progressed = true
        while progressed && selected.count < maxBuildings {
            progressed = false
            for ci in cellOrder {
                if selected.count >= maxBuildings { break }
                let idx = cursors[ci]
                if idx >= cells[ci].count { continue }
                cursors[ci] = idx + 1
                progressed = true
                let b = cells[ci][idx]
                if totalVerts + b.vertsQ.count > maxVertices { continue }
                selected.append(b)
                totalVerts += b.vertsQ.count
            }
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
        return Bld3DEncoder.Output(data: out, buildings: selected.count, vertices: totalVerts)
    }

    // MARK: - 网络与辅助

    private static func mapHeightByte(_ rawH: Double) -> UInt8 {
        let mappedH: Double
        if rawH <= 12.0 {
            mappedH = 12.0 + (rawH / 12.0) * 6.0
        } else if rawH <= 40.0 {
            mappedH = 18.0 + (rawH - 12.0) * 0.78
        } else {
            mappedH = min(68.0, 40.0 + sqrt(rawH - 40.0) * 2.2)
        }
        return UInt8(min(68, max(12, Int(mappedH.rounded()))))
    }

    private static func parseLeadingNumber(_ s: String) -> Double {
        var buf = ""
        for ch in s.trimmingCharacters(in: .whitespaces) {
            if ch.isNumber || ch == "." { buf.append(ch) }
            else if !buf.isEmpty { break }
        }
        return Double(buf) ?? 0
    }

    private static func makeBuildingPoly(poly: [(x: Double, y: Double)], heightM: UInt8,
                                         cxM: Double, cyM: Double, areaM2: Double) -> BuildingPoly? {
        var vertsQ: [(x: Int16, y: Int16)] = []
        vertsQ.reserveCapacity(poly.count)
        for pt in poly {
            let qx = Int32((pt.x * 4.0).rounded())
            let qy = Int32((pt.y * 4.0).rounded())
            guard qx >= -32000 && qx <= 32000 && qy >= -32000 && qy <= 32000 else { return nil }
            let v = (x: Int16(qx), y: Int16(qy))
            if let last = vertsQ.last, last.x == v.x && last.y == v.y { continue }
            vertsQ.append(v)
        }
        if vertsQ.count >= 2, vertsQ.first!.x == vertsQ.last!.x, vertsQ.first!.y == vertsQ.last!.y {
            vertsQ.removeLast()
        }
        guard vertsQ.count >= 3 && vertsQ.count <= 16 else { return nil }
        var qArea2: Int64 = 0
        for k in 0..<vertsQ.count {
            let kn = (k + 1 == vertsQ.count) ? 0 : k + 1
            qArea2 += Int64(vertsQ[k].x) * Int64(vertsQ[kn].y) - Int64(vertsQ[kn].x) * Int64(vertsQ[k].y)
        }
        guard abs(qArea2) >= 64 else { return nil }
        if qArea2 < 0 { vertsQ.reverse() }
        return BuildingPoly(vertsQ: vertsQ, heightM: heightM, cxM: cxM, cyM: cyM, areaM2: areaM2)
    }

    private static func resolveTemplate(shouldCancel: @escaping () -> Bool) -> (template: String?, error: String) {
        lock.lock()
        if let t = cachedTemplate, Date().timeIntervalSince(cachedTemplateAt) < 21_600 {
            lock.unlock()
            return (t, "")
        }
        lock.unlock()

        var req = URLRequest(url: tileJsonURL)
        req.timeoutInterval = 6.0
        req.setValue("MotoNav/1.0", forHTTPHeaderField: "User-Agent")
        let r = fetchSync(req, shouldCancel: shouldCancel, timeout: 6.0)
        guard let data = r.data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tiles = json["tiles"] as? [String],
              let first = tiles.first,
              first.contains("{z}") && first.contains("{x}") && first.contains("{y}") else {
            return (nil, r.error.isEmpty ? "TileJSON无效" : r.error)
        }
        lock.lock()
        cachedTemplate = first
        cachedTemplateAt = Date()
        lock.unlock()
        return (first, "")
    }

    private static func fetchTile(template: String, cachePrefix: String, z: Int, x: Int, y: Int,
                                  shouldCancel: @escaping () -> Bool) -> (data: Data?, error: String) {
        let key = "\(cachePrefix)_z\(z)_\(x)_\(y)"
        lock.lock()
        if let d = memTiles[key] { lock.unlock(); return (d, "") }
        lock.unlock()

        let fileURL = diskDir.appendingPathComponent("\(key).pbf")
        if let disk = try? Data(contentsOf: fileURL), disk.count >= 16 {
            rememberMemTile(key: key, data: disk)
            return (disk, "")
        }

        let urlStr = template
            .replacingOccurrences(of: "{z}", with: "\(z)")
            .replacingOccurrences(of: "{x}", with: "\(x)")
            .replacingOccurrences(of: "{y}", with: "\(y)")
        guard let url = URL(string: urlStr) else { return (nil, "URL无效") }
        var req = URLRequest(url: url)
        req.timeoutInterval = 7.0
        req.setValue("MotoNav/1.0", forHTTPHeaderField: "User-Agent")
        let r = fetchSync(req, shouldCancel: shouldCancel, timeout: 7.0)
        guard let data = r.data, data.count >= 16 else { return (nil, r.error) }

        rememberMemTile(key: key, data: data)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
        return (data, "")
    }

    private static func rememberMemTile(key: String, data: Data) {
        lock.lock(); defer { lock.unlock() }
        if memTiles[key] == nil {
            memOrder.append(key)
            if memOrder.count > 24 {
                let oldest = memOrder.removeFirst()
                memTiles.removeValue(forKey: oldest)
            }
        }
        memTiles[key] = data
    }

    private static func fetchSync(_ req: URLRequest, shouldCancel: @escaping () -> Bool, timeout: Double) -> (data: Data?, error: String) {
        let sem = DispatchSemaphore(value: 0)
        var out: Data?
        var errMsg = ""
        let task = URLSession.shared.dataTask(with: req) { data, resp, err in
            defer { sem.signal() }
            if let err { errMsg = err.localizedDescription; return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 { out = data }
            else { errMsg = "HTTP \(code)" }
        }
        task.resume()
        var elapsed = 0.0
        while sem.wait(timeout: .now() + 0.1) == .timedOut {
            if shouldCancel() { task.cancel(); return (nil, "已取消") }
            elapsed += 0.1
            if elapsed >= timeout { task.cancel(); return (nil, "超时(\(Int(timeout))s)") }
        }
        return (out, errMsg)
    }

    #if canImport(UIKit)
    private static func decodeRGBA(_ data: Data) -> (pixels: [UInt32], w: Int, h: Int)? {
        guard let img = UIImage(data: data), let cg = img.cgImage else { return nil }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0, w <= 2048, h <= 2048 else { return nil }
        var px = [UInt32](repeating: 0, count: w * h)
        let ok = px.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (px, w, h) : nil
    }
    #else
    private static func decodeRGBA(_ data: Data) -> (pixels: [UInt32], w: Int, h: Int)? { nil }
    #endif

    // MARK: - Protobuf & Mercator Helpers

    private static func readVarint(_ buf: UnsafePointer<UInt8>, _ start: Int, _ end: Int) -> (UInt64, Int)? {
        var i = start
        var shift: UInt64 = 0
        var val: UInt64 = 0
        while i < end && shift < 64 {
            let b = buf[i]; i += 1
            val |= UInt64(b & 0x7F) << shift
            if (b & 0x80) == 0 { return (val, i) }
            shift += 7
        }
        return nil
    }

    private static func skipField(_ buf: UnsafePointer<UInt8>, _ start: Int, _ end: Int, wt: UInt64) -> Int? {
        switch wt {
        case 0: return readVarint(buf, start, end)?.1
        case 1: return start + 8 <= end ? start + 8 : nil
        case 2:
            guard let (ln, s) = readVarint(buf, start, end), s + Int(ln) <= end else { return nil }
            return s + Int(ln)
        case 5: return start + 4 <= end ? start + 4 : nil
        default: return nil
        }
    }

    private static func parseValue(_ buf: UnsafePointer<UInt8>, _ start: Int, _ end: Int) -> MvtVal {
        var i = start
        while i < end {
            guard let (key, ni) = readVarint(buf, i, end) else { return .none }
            i = ni
            let tag = key >> 3, wt = key & 7
            switch (tag, wt) {
            case (1, 2):
                guard let (ln, s) = readVarint(buf, i, end), s + Int(ln) <= end else { return .none }
                return .string(String(decoding: UnsafeBufferPointer(start: buf + s, count: Int(ln)), as: UTF8.self))
            case (2, 5):
                guard i + 4 <= end else { return .none }
                let bits = UInt32(buf[i]) | (UInt32(buf[i + 1]) << 8) | (UInt32(buf[i + 2]) << 16) | (UInt32(buf[i + 3]) << 24)
                return .number(Double(Float(bitPattern: bits)))
            case (3, 1):
                guard i + 8 <= end else { return .none }
                var bits: UInt64 = 0
                for b in 0..<8 { bits |= UInt64(buf[i + b]) << (b * 8) }
                return .number(Double(bitPattern: bits))
            case (4, 0):
                guard let (v, _) = readVarint(buf, i, end) else { return .none }
                return .number(Double(Int64(bitPattern: v)))
            case (5, 0):
                guard let (v, _) = readVarint(buf, i, end) else { return .none }
                return .number(Double(v))
            case (6, 0):
                guard let (v, _) = readVarint(buf, i, end) else { return .none }
                return .number(Double(zigzagDecode64(v)))
            case (7, 0):
                guard let (v, _) = readVarint(buf, i, end) else { return .none }
                return .bool(v != 0)
            default:
                guard let sk = skipField(buf, i, end, wt: wt) else { return .none }
                i = sk
            }
        }
        return .none
    }

    private static func zigzagDecode(_ v: UInt64) -> Int {
        Int(Int64(bitPattern: (v >> 1) ^ (0 &- (v & 1))))
    }

    private static func zigzagDecode64(_ v: UInt64) -> Int64 {
        Int64(bitPattern: (v >> 1) ^ (0 &- (v & 1)))
    }

    private static func tileX(lng: Double, z: Int) -> Int {
        let n = Double(1 << z)
        return min((1 << z) - 1, max(0, Int(floor((lng + 180.0) / 360.0 * n))))
    }

    private static func tileY(lat: Double, z: Int) -> Int {
        let clamped = min(85.0511, max(-85.0511, lat))
        let rad = clamped * Double.pi / 180.0
        let n = Double(1 << z)
        let y = (1.0 - log(tan(rad) + 1.0 / cos(rad)) / Double.pi) * 0.5 * n
        return min((1 << z) - 1, max(0, Int(floor(y))))
    }

    private static func tileYToLat(_ y: Double, n: Double) -> Double {
        atan(sinh(Double.pi * (1.0 - 2.0 * y / n))) * 180.0 / Double.pi
    }

    private static func appendU16(_ d: inout Data, _ v: UInt16) {
        d.append(UInt8(v & 0xFF)); d.append(UInt8(v >> 8))
    }

    private static func appendI16(_ d: inout Data, _ v: Int16) {
        appendU16(&d, UInt16(bitPattern: v))
    }

    private static func appendI32(_ d: inout Data, _ v: Int32) {
        let u = UInt32(bitPattern: v)
        d.append(UInt8(u & 0xFF)); d.append(UInt8((u >> 8) & 0xFF))
        d.append(UInt8((u >> 16) & 0xFF)); d.append(UInt8((u >> 24) & 0xFF))
    }
}
