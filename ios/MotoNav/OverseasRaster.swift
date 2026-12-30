import Foundation
import UIKit
import MapKit
import CoreLocation

/// 国外导航底图（0.16.2.195 升级全样式 + 自动 3D 建筑）：
/// - 样式 0「原版」/ 10「卫星图」：16 色自携带调色板（Google labels:off / Apple 去字修补）；
/// - 样式 5「极简黑白」：2 类语义纯道路；
/// - 样式 1「罪恶都市」/ 14「GTA6」/ 15「矢量3D鸟瞰」/ 16「昼夜通透」/ 17「VICE通透」：
///   4 类语义底图（0街区/1道路/2绿地/3水系），由固件按所选主题实时上色并做 Tilt3D 透视；
///   其中 15/16/17 自动叠加 3D 建筑轮廓（Google 单次 HTTP 染色提取，锁屏也可取；Apple 双快照差分提取）。
/// 国际坐标 WGS-84：MapKit / Google 均为 WGS-84，不做任何 GCJ 转换。
enum OverseasRaster {
    struct Fail: LocalizedError {
        let msg: String
        init(_ m: String) { msg = m }
        var errorDescription: String? { msg }
    }

    static let tilePx = 1200                // 固件协议固定 1200×1200 / 2000mm每px（2m/px），2400m 见方
    static let halfMeters = 1200.0
    private static let lease = NSLock()     // 快照串行，避免资源争用

    /// 生成一块国外底图包：先用户所选源，失败自动换另一家（0.16.2.216 恢复 .184 的双源兜底）。
    /// 某一块成功后本次运行固定用这个源，避免同一条路线上半 Google 半 Apple。
    static func build(_ f: MapGeo.Frame, cx: Double, cy: Double, provider: OverseasProvider,
                      style: Int = 0, includeBuildings: Bool = false,
                      shouldCancel: @escaping () -> Bool) throws -> (packet: Data, used: OverseasProvider) {
        precondition(!Thread.isMainThread)
        while !lease.try() { if shouldCancel() { throw MapProcessingError.cancelled }; Thread.sleep(forTimeInterval: 0.05) }
        defer { lease.unlock() }

        // 首选源失败时换另一家：Google Static 可能没启用/被墙，Apple 快照也可能超时。
        var order: [OverseasProvider] = [provider, provider == .apple ? .google : .apple]
        if let cached = resolvedProvider[provider.rawValue] {
            order = [cached, cached == .apple ? .google : .apple]
        }
        var failures: [String] = []
        for candidate in order {
            if shouldCancel() { throw MapProcessingError.cancelled }
            do {
                let packet = try buildOnce(f, cx: cx, cy: cy, provider: candidate, style: style,
                                           includeBuildings: includeBuildings, shouldCancel: shouldCancel)
                resolvedProvider[provider.rawValue] = candidate
                return (packet, candidate)
            } catch {
                if let e = error as? MapProcessingError, case .cancelled = e { throw error }
                failures.append("\(candidate.label)：\(error.localizedDescription)")
            }
        }
        throw Fail("国外底图失败（" + failures.joined(separator: "；") + "）")
    }

    /// 本次运行里已经确认可用的底图源；key = 用户选择的源，value = 实际出图的源。
    private static var resolvedProvider: [Int: OverseasProvider] = [:]

    private static func buildOnce(_ f: MapGeo.Frame, cx: Double, cy: Double, provider: OverseasProvider,
                                  style: Int, includeBuildings: Bool,
                                  shouldCancel: @escaping () -> Bool) throws -> Data {
        let centerLat = f.lat(cy), centerLng = f.lng(cx)
        let half = halfMeters
        let mmPerPx = 2000
        let x0 = Int((cx - half).rounded()), y0 = Int((cy + half).rounded())
        if shouldCancel() { throw MapProcessingError.cancelled }

        // 1) 卫星图（样式 10）：0.16.2.258 升级近景 1300m 高清覆盖（satHalf=650m，Apple 2x 超采 1600² 降采 800² / Google z17 scale=2）+ 固件边缘锐化插值
        if style == 10 {
            let satHalf = 650.0
            let sx0 = Int((cx - satHalf).rounded()), sy0 = Int((cy + satHalf).rounded())
            var raw: (pixels: [UInt32], w: Int, h: Int)
            switch provider {
            case .apple:
                raw = try appleSnapshot(lat: centerLat, lng: centerLng, meters: satHalf * 2,
                                        satellite: true, showsBuildings: false, forceLight: false,
                                        sizePx: 800, scale: 2.0, shouldCancel: shouldCancel)
                if SatelliteRaster.isBlankOrUniform(raw.pixels), !shouldCancel() {
                    Thread.sleep(forTimeInterval: 1.0)
                    raw = try appleSnapshot(lat: centerLat, lng: centerLng, meters: satHalf * 2,
                                            satellite: true, showsBuildings: false, forceLight: false,
                                            sizePx: 800, scale: 2.0, shouldCancel: shouldCancel)
                }
            case .google:
                raw = try googleStatic(lat: centerLat, lng: centerLng, meters: satHalf * 2,
                                       mode: .satellite, shouldCancel: shouldCancel)
            }
            guard !shouldCancel() else { throw MapProcessingError.cancelled }
            let packet = try SatelliteRaster.encodeAdaptive(raw: raw.pixels, srcW: raw.w, srcH: raw.h,
                                                            frameId: f.id, x0: sx0, y0: sy0, half: satHalf,
                                                            shouldCancel: shouldCancel)
            guard packet.count >= 49, packet.count <= 480_000 else {
                throw Fail("\(provider.label)卫星图体积异常（\(packet.count / 1024) KB）")
            }
            return packet
        }

        // 2) 原版（样式 0）：走 16 色自携带调色板通道
        if style == 0 {
            let raw: (pixels: [UInt32], w: Int, h: Int)
            switch provider {
            case .apple:
                raw = try appleSnapshot(lat: centerLat, lng: centerLng, meters: half * 2,
                                        satellite: false, showsBuildings: false, forceLight: false,
                                        sizePx: 1024, scale: 2.0, shouldCancel: shouldCancel)
            case .google:
                raw = try googleStatic(lat: centerLat, lng: centerLng, meters: half * 2,
                                       mode: .roadmapClean, shouldCancel: shouldCancel)
            }
            guard !shouldCancel() else { throw MapProcessingError.cancelled }
            let packet = try encodePaletteAdaptive(raw: raw, stripAppleText: provider == .apple,
                                                   frameId: f.id, x0: x0, y0: y0, mmPerPx: mmPerPx,
                                                   shouldCancel: shouldCancel)
            guard RasterPacket.valid(packet) else { throw Fail("\(provider.label)底图编码失败") }
            return packet
        }

        // 3) 语义样式（1 罪恶都市 / 5 极简黑白 / 14 GTA6 / 15 矢量3D鸟瞰 / 16 昼夜通透 / 17 GTA通透 / 19 立体城市3D / 20 Beeline 极简线稿）：
        //    样式 16/17/18 的 3D 建筑由 M04 独立提供；样式 19 启用两档 3D 建筑 + 主干道/路缘/投影增强；样式 20 与 5 走纯净道路线稿。
        let isMinimal = (style == 5 || style == 20)
        let isGlass = (style == 16 || style == 17)
        let isPrism = (style == 19)
        // 0.16.2.238：海外样式 19 的 3D 建筑改由 OverseasMvtBuildings 直接从 OpenFreeMap z14 矢量瓦片提取（Google/Apple 通用，真实楼高），
        // 栅格层仅需 1 次纯净 2D 道路/绿地/水系底图，彻底消除 Google 无建筑与 Apple 平面楼廓问题。
        let wantBuildings = !isPrism && (style == 15 || style == 1 || style == 14) && includeBuildings

        let packet: Data
        switch provider {
        case .google:
            packet = try buildGoogleSemantic(frameId: f.id, x0: x0, y0: y0, mmPerPx: mmPerPx,
                                             lat: centerLat, lng: centerLng, meters: half * 2,
                                             minimal: isMinimal, isGlass: isGlass, isPrism: isPrism,
                                             wantBuildings: wantBuildings, shouldCancel: shouldCancel)
        case .apple:
            packet = try buildAppleSemantic(frameId: f.id, x0: x0, y0: y0, mmPerPx: mmPerPx,
                                            lat: centerLat, lng: centerLng, meters: half * 2,
                                            minimal: isMinimal, isGlass: isGlass, isPrism: isPrism,
                                            wantBuildings: wantBuildings, shouldCancel: shouldCancel)
        }
        guard RasterPacket.valid(packet) else { throw Fail("\(provider.label)语义底图编码失败") }
        return packet
    }

    // MARK: - Google 语义底图 + 单次 HTTP 3D 建筑提取（支持锁屏后台）

    private static func buildGoogleSemantic(frameId: Int, x0: Int, y0: Int, mmPerPx: Int,
                                            lat: Double, lng: Double, meters: Double,
                                            minimal: Bool, isGlass: Bool, isPrism: Bool, wantBuildings: Bool,
                                            shouldCancel: @escaping () -> Bool) throws -> Data {
        // 1) 全域 2400m×2400m 语义底图（zoom=15，道路/绿地/水系一次取齐）
        let raw = try googleStatic(lat: lat, lng: lng, meters: meters, mode: .semantic, shouldCancel: shouldCancel)
        guard !shouldCancel() else { throw MapProcessingError.cancelled }

        let n = tilePx
        var roads = [UInt8](repeating: 0, count: n * n)

        // 最近邻采样到 1200×1200，避免抗锯齿混色破坏纯色语义边界
        for y in 0..<n {
            let sy = min(raw.h - 1, y * raw.h / n) * raw.w
            let dstRow = y * n
            for x in 0..<n {
                let sx = min(raw.w - 1, x * raw.w / n)
                let p = raw.pixels[sy + sx]
                let r = Int((p >> 16) & 255), g = Int((p >> 8) & 255), b = Int(p & 255)
                if r >= 240 && g >= 240 && b >= 240 {
                    // 白色道路
                    roads[dstRow + x] = 1
                } else if !minimal && b >= 170 && b > r + 60 && b > g + 35 {
                    // 蓝色水系
                    roads[dstRow + x] = 3
                } else if !minimal && g >= 145 && g > r + 45 && g > b + 35 {
                    // 绿色公园/绿地
                    roads[dstRow + x] = 2
                } else {
                    roads[dstRow + x] = 0
                }
            }
        }

        // 2) 0.16.2.237：样式 19 走 Google zoom=16 全幅独立建筑（landscape.man_made.building）+ Apple 2×2 前台兜底
        if wantBuildings && !shouldCancel() {
            var (roofs, bldMarks) = fetchGoogleBuildingsGrid(lat: lat, lng: lng, meters: meters, n: n, shouldCancel: shouldCancel)
            if bldMarks < 40 && !shouldCancel() && isAppForeground() {
                let appleFallback = fetchAppleBuildingsGrid(lat: lat, lng: lng, meters: meters, n: n, shouldCancel: shouldCancel)
                if appleFallback.marks > bldMarks {
                    roofs = appleFallback.roofs
                    bldMarks = appleFallback.marks
                }
            }
            if bldMarks >= 24,
               let bld = try? AmapBuildings.apply(roofs, base: roads, w: n, h: n, twoTier: isGlass || isPrism),
               AmapCapturePolicy.completed(bld) {
                let finalIdx = isPrism ? AmapBuildings.enhancePrism3D(bld.pixels, w: n, h: n)
                                       : (isGlass ? AmapBuildings.enhanceDayNightGlass(bld.pixels, w: n, h: n) : bld.pixels)
                let bldPkt = MapGeo.encodeRaster(frameId: frameId, x0: x0, y0: y0, w: n, h: n,
                                                 mmPerPx: mmPerPx | RasterPacket.flag, idx: finalIdx)
                if RasterPacket.valid(bldPkt) { return bldPkt }
            }
        }
        return MapGeo.encodeRaster(frameId: frameId, x0: x0, y0: y0, w: n, h: n, mmPerPx: mmPerPx, idx: roads)
    }

    // MARK: - 0.16.2.201 海外 M04 3D 双快照（MKMapSnapshotter 24° 倾角 + iOS16 realistic 3D 建筑，Apple/Google 源通用，免 Key）

    /// 海外前景/沿线预缓存 M04 3D：
    /// - Apple Maps 在 camDist > ~600m 时会关闭 3D 建筑 LOD，且 iOS 16+ 需 MKStandardMapConfiguration(elevationStyle: .realistic)
    ///   才会稳定挤出 3D 立体屋顶与阴影侧墙；若遇山地地形偏移导致 realistic 差分无效，自动回退 legacy showsBuildings=true。
    static func captureM04(frame f: MapGeo.Frame, ax: Double, ay: Double, bearing: Double,
                           targetMpp: Double = AmapCaptureHost.m04GlassTargetMpp,
                           centerForward: Double = 95.0,
                           deadline: Date? = nil,   // 0.16.2.233 移动中硬截止（与 Google 同一截止）
                           completion: @escaping (Result<AmapCaptureHost.M04Shot, Error>) -> Void) {
        let side = AmapCaptureHost.m04Side
        // Apple Maps 3D 建筑 LOD 门限约 zoom >= 17（camDist <= ~550m）；0.16.2.223 pitch 28°→24° 与 Google 新倾角对齐，切换数据源视角不跳变
        // 0.16.2.226：0.55→0.70 m/px 扩大帧覆盖（291→371m 见方）。旧窄帧 +
        // 快照慢导致前景帧稀疏、后台缓存锚点间有洞，切后台地图消失；
        // camDist 因子同步 1.55→1.40 保持 ~519m 在 LOD 关楼门限内。
        let effectiveMpp = min(targetMpp, 0.85)   // 0.16.2.231：上限 0.70→0.85m/px，帧见方 371→450m，与 Google 1.10 宽幅靠拢
        let effectiveFwd = min(centerForward, 110.0)   // 0.16.2.231：90→110m，宽幅帧前向覆盖同步外推
        let tilt = 22.0   // 0.16.2.224：24→22°，与 Google 20° 靠拢减双重透视拉伸
        let rad = bearing * Double.pi / 180.0
        let cx = ax + sin(rad) * effectiveFwd
        let cy = ay + cos(rad) * effectiveFwd
        let centerCoord = CLLocationCoordinate2D(latitude: f.lat(cy), longitude: f.lng(cx))
        let spanM = Double(side) * effectiveMpp
        let camDist = spanM * 1.22   // 0.16.2.231：因子 1.40→1.22 同步 0.85m/px，camDist 519→~550m 贴 LOD 门限上限换宽幅（待实测楼是否仍挤出）

        // 0.16.2.223：完成回调只触发一次 + 15s 超时看门狗。MKMapSnapshotter 偶发不回调时
        // 若无看门狗，MapFeeder.mfcBusy 会永久置位、海外 3D 帧流卡死；超时后按失败回退，
        // 迟到的快照回调被 finished 吞掉，不会二次完成。finish 统一切回主队列串行判定。
        var finished = false
        var timeoutWork: DispatchWorkItem?
        func finish(_ result: Result<AmapCaptureHost.M04Shot, Error>) {
            DispatchQueue.main.async {
                if finished { return }
                finished = true
                timeoutWork?.cancel(); timeoutWork = nil
                completion(result)
            }
        }
        let watchdog = DispatchWorkItem {
            if finished { return }
            finished = true
            completion(.failure(Fail("海外 Apple M04 快照超时")))
        }
        timeoutWork = watchdog
        // 0.16.2.233：看门狗收紧到硬截止（Google 回退 Apple 也受同一截止约束，
        // 不再串行双拍最坏 15+15s）。
        let budget = min(15.0, max(0.5, deadline?.timeIntervalSinceNow ?? 15.0))
        DispatchQueue.main.asyncAfter(deadline: .now() + budget, execute: watchdog)

        func makeOpts(buildings: Bool, realistic: Bool) -> MKMapSnapshotter.Options {
            let opts = MKMapSnapshotter.Options()
            opts.size = CGSize(width: side, height: side)
            opts.scale = 1.0
            opts.traitCollection = UITraitCollection(userInterfaceStyle: .light)
            if buildings, realistic, #available(iOS 17.0, *) {
                let cfg = MKStandardMapConfiguration(elevationStyle: .realistic)
                cfg.pointOfInterestFilter = .excludingAll
                cfg.showsTraffic = false
                opts.preferredConfiguration = cfg
            } else {
                opts.mapType = .standard
                opts.showsBuildings = buildings
                opts.pointOfInterestFilter = .excludingAll
            }
            let cam = MKMapCamera(lookingAtCenter: centerCoord, fromDistance: camDist, pitch: CGFloat(tilt), heading: bearing)
            opts.camera = cam
            return opts
        }

        func worldCoord(forward: Double, lateral: Double) -> CLLocationCoordinate2D {
            let north = forward * cos(rad) - lateral * sin(rad)
            let east = forward * sin(rad) + lateral * cos(rad)
            return CLLocationCoordinate2D(latitude: f.lat(ay + north), longitude: f.lng(ax + east))
        }

        DispatchQueue.main.async {
            guard UIApplication.shared.applicationState == .active else {
                finish(.failure(MapProcessingError.cancelled))
                return
            }
            let snapPlain = MKMapSnapshotter(options: makeOpts(buildings: false, realistic: false))
            snapPlain.start { s1, e1 in
                if let e1 { DispatchQueue.main.async { finish(.failure(e1)) }; return }
                guard let s1, let cg1 = s1.image.cgImage else {
                    DispatchQueue.main.async { finish(.failure(Fail("海外 M04 无底图快照"))) }; return
                }
                let carPt = s1.point(for: worldCoord(forward: 0, lateral: 0))
                let rightPt = s1.point(for: worldCoord(forward: 0, lateral: 50))
                let leftPt = s1.point(for: worldCoord(forward: 0, lateral: -50))
                let fwdPt = s1.point(for: worldCoord(forward: 25, lateral: 0))
                let backPt = s1.point(for: worldCoord(forward: -25, lateral: 0))
                let dxPx = max(1.0, hypot(Double(rightPt.x - leftPt.x), Double(rightPt.y - leftPt.y)))
                let dyPx = max(1.0, hypot(Double(fwdPt.x - backPt.x), Double(fwdPt.y - backPt.y)))
                let mmX = max(250, min(4000, Int((100_000.0 / dxPx).rounded())))
                let mmY = max(250, min(4000, Int((50_000.0 / dyPx).rounded())))
                let au = max(16, min(side - 16, Int(carPt.x.rounded())))
                let av = max(16, min(side - 16, Int(carPt.y.rounded())))
                let zoomApprox = log2(156543.03392 * cos(centerCoord.latitude * .pi / 180.0) / max(0.2, Double(mmX) / 1000.0))

                let snapBld = MKMapSnapshotter(options: makeOpts(buildings: true, realistic: true))
                snapBld.start { s2, e2 in
                    if let e2 { DispatchQueue.main.async { finish(.failure(e2)) }; return }
                    guard let s2, let cg2 = s2.image.cgImage else {
                        DispatchQueue.main.async { finish(.failure(Fail("海外 M04 无建筑快照"))) }; return
                    }
                    DispatchQueue.global(qos: .userInitiated).async {
                        do {
                            let p1 = try decodePixelsExact(cg1, width: side, height: side)
                            let p2 = try decodePixelsExact(cg2, width: side, height: side)
                            let m1 = MapfcEncoder.buildingMask(plain: p1, with: p2, w: side, h: side, shading: .apple, bearing: bearing)
                            // 0.16.2.224：验收按楼像素数而非块数（旧 count>=3 时 3 个标签碎块就能过关）
                            if let m1, m1.pixels >= 600 {
                                let shot = AmapCaptureHost.M04Shot(
                                    plain: p1, withBuildings: p2, width: side, height: side,
                                    au: au, av: av, mmX: mmX, mmY: mmY,
                                    bearing: bearing, pitch: tilt, zoom: zoomApprox
                                )
                                DispatchQueue.main.async { finish(.success(shot)) }
                                return
                            }
                            // 兜底：若 realistic 因地形/护城河高差导致差分超阈或出楼过少，改用 flat+showsBuildings=true 重拍一次
                            // 0.16.2.233：硬截止剩余 ≤1.5s 不再第三拍，宁可楼少不要迟到。
                            if let deadline, deadline.timeIntervalSinceNow <= 1.5 {
                                DispatchQueue.main.async {
                                    finish(.failure(Fail("Apple M04 无建筑 NO_BLD best=\(m1?.pixels ?? 0)px（截止内不第三拍）")))
                                }
                                return
                            }
                            DispatchQueue.main.async {
                                let snapLegacy = MKMapSnapshotter(options: makeOpts(buildings: true, realistic: false))
                                snapLegacy.start { s3, _ in
                                    DispatchQueue.global(qos: .userInitiated).async {
                                        var bestP2 = p2
                                        var bestPx = m1?.pixels ?? 0
                                        if let cg3 = s3?.image.cgImage,
                                           let p3 = try? decodePixelsExact(cg3, width: side, height: side),
                                           let m3 = MapfcEncoder.buildingMask(plain: p1, with: p3, w: side, h: side, shading: .apple, bearing: bearing),
                                           m3.pixels > bestPx {
                                            bestP2 = p3
                                            bestPx = m3.pixels
                                        }
                                        // 0.16.2.229 零楼不算成功（断点 1b Apple 同病）：realistic+legacy
                                        // 两拍 best <600px 返回 failure 标记，不再无条件 success 发零楼帧。
                                        guard bestPx >= 600 else {
                                            DispatchQueue.main.async {
                                                finish(.failure(Fail("Apple M04 无建筑 NO_BLD best=\(bestPx)px")))
                                            }
                                            return
                                        }
                                        let shot = AmapCaptureHost.M04Shot(
                                            plain: p1, withBuildings: bestP2, width: side, height: side,
                                            au: au, av: av, mmX: mmX, mmY: mmY,
                                            bearing: bearing, pitch: tilt, zoom: zoomApprox
                                        )
                                        DispatchQueue.main.async { finish(.success(shot)) }
                                    }
                                }
                            }
                        } catch {
                            DispatchQueue.main.async { finish(.failure(error)) }
                        }
                    }
                }
            }
        }
    }

    private static func decodePixelsExact(_ cg: CGImage, width: Int, height: Int) throws -> [UInt32] {
        var pixels = [UInt32](repeating: 0, count: width * height)
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { throw Fail("海外 M04 像素解码失败") }
        return pixels
    }

    private static func isAppForeground() -> Bool {
        if Thread.isMainThread { return UIApplication.shared.applicationState == .active }
        var active = false
        DispatchQueue.main.sync { active = (UIApplication.shared.applicationState == .active) }
        return active
    }

    /// 0.16.2.237：以 zoom=16（scale=2，1280×1280px/块）并发抓取覆盖完整 2400m×2400m 瓦片的 Google Static Maps 独立建筑轮廓，
    /// 彻底修复 zoom=17 仅覆盖中心 1200m 导致圆屏上半幅截断无楼的问题；高纬度地区自动升为 3×3 网格保证 100% 满幅覆盖。
    private static func fetchGoogleBuildingsGrid(lat: Double, lng: Double, meters: Double, n: Int,
                                                 shouldCancel: @escaping () -> Bool) -> (roofs: [UInt32], marks: Int) {
        var roofs = [UInt32](repeating: 0xFFF8F9FA, count: n * n)
        let cosLat = max(0.2, cos(lat * .pi / 180.0))
        let z = 16
        let tileMeters = (156543.03392 * cosLat / Double(1 << z)) * 640.0
        let halfTile = tileMeters * 0.5
        let mPerPxGlobal = meters / Double(n) // 2.0 m/px
        let gridN = (tileMeters * 2.0 >= meters * 0.90) ? 2 : 3
        var offsets = [(dx: Double, dy: Double)]()
        for gy in 0..<gridN {
            let dy = (Double(gridN - 1) * 0.5 - Double(gy)) * tileMeters
            for gx in 0..<gridN {
                let dx = (Double(gx) - Double(gridN - 1) * 0.5) * tileMeters
                offsets.append((dx, dy))
            }
        }
        var results = [(pixels: [UInt32], w: Int, h: Int)?](repeating: nil, count: offsets.count)
        let lock = NSLock()
        let group = DispatchGroup()
        for (i, off) in offsets.enumerated() {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                if shouldCancel() { return }
                let tLat = lat + off.dy / 111_320.0
                let tLng = lng + off.dx / (111_320.0 * cosLat)
                if let shot = try? googleStaticZoom(lat: tLat, lng: tLng, zoom: z, mode: .semanticWithBuildings, shouldCancel: shouldCancel) {
                    lock.lock(); results[i] = shot; lock.unlock()
                }
            }
        }
        group.wait()
        if shouldCancel() { return (roofs, 0) }

        var marks = 0
        for (i, shotOpt) in results.enumerated() {
            guard let shot = shotOpt, shot.w > 0, shot.h > 0 else { continue }
            let off = offsets[i]
            let tileLeftM = off.dx - halfTile
            let tileTopM = off.dy + halfTile
            let gx0 = max(0, Int(floor((tileLeftM + meters * 0.5) / mPerPxGlobal)))
            let gx1 = min(n - 1, Int(ceil((tileLeftM + tileMeters + meters * 0.5) / mPerPxGlobal)))
            let gy0 = max(0, Int(floor((meters * 0.5 - tileTopM) / mPerPxGlobal)))
            let gy1 = min(n - 1, Int(ceil((meters * 0.5 - (tileTopM - tileMeters)) / mPerPxGlobal)))
            guard gx0 <= gx1, gy0 <= gy1 else { continue }
            for gy in gy0...gy1 {
                let worldNorthM = meters * 0.5 - (Double(gy) + 0.5) * mPerPxGlobal
                let fracY = (tileTopM - worldNorthM) / tileMeters
                if fracY < 0 || fracY >= 1 { continue }
                let sy = min(shot.h - 1, max(0, Int(fracY * Double(shot.h)))) * shot.w
                let dstRow = gy * n
                for gx in gx0...gx1 {
                    let worldEastM = (Double(gx) + 0.5) * mPerPxGlobal - meters * 0.5
                    let fracX = (worldEastM - tileLeftM) / tileMeters
                    if fracX < 0 || fracX >= 1 { continue }
                    let sx = min(shot.w - 1, max(0, Int(fracX * Double(shot.w))))
                    let p = shot.pixels[sy + sx]
                    let r = Int((p >> 16) & 255), g = Int((p >> 8) & 255), b = Int(p & 255)
                    if r >= 165 && b >= 165 && g <= 115 && (r - g) >= 50 && (b - g) >= 50 {
                        if roofs[dstRow + gx] != 0xFFFF00FF {
                            roofs[dstRow + gx] = 0xFFFF00FF
                            marks += 1
                        }
                    }
                }
            }
        }
        return (roofs, marks)
    }

    /// 0.16.2.237：Apple MapKit 2×2 近景双快照差分建筑轮廓（每象限 1200m / 600px，确保 zoom>=16.5 完整出现独立楼栋）
    private static func fetchAppleBuildingsGrid(lat: Double, lng: Double, meters: Double, n: Int,
                                                shouldCancel: @escaping () -> Bool) -> (roofs: [UInt32], marks: Int) {
        var roofs = [UInt32](repeating: 0xFFF8F9FA, count: n * n)
        let half = meters * 0.5
        let quadM = half
        let quadPx = n / 2
        let cosLat = max(0.2, cos(lat * .pi / 180.0))
        var marks = 0
        for ty in 0...1 {
            for tx in 0...1 {
                if shouldCancel() { return (roofs, 0) }
                let dx = (tx == 0 ? -0.5 : 0.5) * quadM
                let dy = (ty == 0 ? 0.5 : -0.5) * quadM
                let qLat = lat + dy / 111_320.0
                let qLng = lng + dx / (111_320.0 * cosLat)
                guard let s0 = try? appleSnapshot(lat: qLat, lng: qLng, meters: quadM,
                                                  satellite: false, showsBuildings: false, forceLight: true,
                                                  sizePx: quadPx, scale: 1.0, shouldCancel: shouldCancel),
                      let s1 = try? appleSnapshot(lat: qLat, lng: qLng, meters: quadM,
                                                  satellite: false, showsBuildings: true, forceLight: true,
                                                  sizePx: quadPx, scale: 1.0, shouldCancel: shouldCancel),
                      s0.w == quadPx, s0.h == quadPx, s1.w == quadPx, s1.h == quadPx,
                      let diff = try? AmapBuildings.difference(without: s0.pixels, with: s1.pixels) else {
                    continue
                }
                for j in 0..<quadPx {
                    let dstRow = (ty * quadPx + j) * n + tx * quadPx
                    let srcRow = j * quadPx
                    for i in 0..<quadPx where diff[srcRow + i] == 0xFFFF00FF {
                        roofs[dstRow + i] = 0xFFFF00FF
                        marks += 1
                    }
                }
            }
        }
        return (roofs, marks)
    }

    // MARK: - Apple 语义底图 + 双快照差分 3D 建筑提取

    private static func buildAppleSemantic(frameId: Int, x0: Int, y0: Int, mmPerPx: Int,
                                           lat: Double, lng: Double, meters: Double,
                                           minimal: Bool, isGlass: Bool, isPrism: Bool, wantBuildings: Bool,
                                           shouldCancel: @escaping () -> Bool) throws -> Data {
        let n = tilePx
        // 强制浅色外观 (.light)，保证水系/绿地/道路/街区 RGB 特征稳定，不受系统深色模式干扰
        let plainRaw = try appleSnapshot(lat: lat, lng: lng, meters: meters,
                                         satellite: false, showsBuildings: false, forceLight: true,
                                         sizePx: n, scale: 1.0, shouldCancel: shouldCancel)
        guard !shouldCancel() else { throw MapProcessingError.cancelled }

        let cleaned = eraseTextInpaint(plainRaw.pixels, w: plainRaw.w, h: plainRaw.h)
        let roads = classifyAppleOverseasBase(cleaned, w: plainRaw.w, h: plainRaw.h, target: n, minimal: minimal)

        if wantBuildings && !shouldCancel() {
            let grid = fetchAppleBuildingsGrid(lat: lat, lng: lng, meters: meters, n: n, shouldCancel: shouldCancel)
            if grid.marks >= 24,
               let bld = try? AmapBuildings.apply(grid.roofs, base: roads, w: n, h: n, twoTier: isGlass || isPrism),
               AmapCapturePolicy.completed(bld) {
                let finalIdx = isPrism ? AmapBuildings.enhancePrism3D(bld.pixels, w: n, h: n)
                                       : (isGlass ? AmapBuildings.enhanceDayNightGlass(bld.pixels, w: n, h: n) : bld.pixels)
                let bldPkt = MapGeo.encodeRaster(frameId: frameId, x0: x0, y0: y0, w: n, h: n,
                                                 mmPerPx: mmPerPx | RasterPacket.flag, idx: finalIdx)
                if RasterPacket.valid(bldPkt) { return bldPkt }
            }
        }
        return MapGeo.encodeRaster(frameId: frameId, x0: x0, y0: y0, w: n, h: n, mmPerPx: mmPerPx, idx: roads)
    }

    /// 海外 M04 专用 Apple 浅色底图 4 类语义分类（先擦文字再分类，不把浅米色街区/球场误判为纯白道路）
    static func classifyAppleForM04(_ pixels: [UInt32], w: Int, h: Int) -> [UInt8] {
        let cleaned = eraseTextInpaint(pixels, w: w, h: h)
        var out = [UInt8](repeating: MapGeo.PX_BLOCK, count: w * h)
        for i in 0..<(w * h) {
            let p = cleaned[i]
            let r = Int((p >> 16) & 255), g = Int((p >> 8) & 255), b = Int(p & 255)
            let maxC = max(r, max(g, b)), minC = min(r, min(g, b)), sat = maxC - minC
            if b >= 175 && b - r >= 22 && b >= g {
                out[i] = MapGeo.PX_WATER
            } else if g >= 175 && g - r >= 12 && g - b >= 14 {
                out[i] = MapGeo.PX_PARK
            } else if (r >= 249 && g >= 249 && b >= 249)
                || (r >= 240 && g >= 185 && r - b >= 38 && sat >= 35) {
                out[i] = MapGeo.PX_ROAD
            } else {
                out[i] = MapGeo.PX_BLOCK
            }
        }
        return out
    }

    /// Apple 浅色标准底图 4 类语义分类（0 街区 / 1 道路 / 2 绿地 / 3 水系）
    private static func classifyAppleOverseasBase(_ pixels: [UInt32], w: Int, h: Int, target n: Int, minimal: Bool) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: n * n)
        for y in 0..<n {
            let sy = min(h - 1, y * h / n) * w
            let row = y * n
            for x in 0..<n {
                let sx = min(w - 1, x * w / n)
                let p = pixels[sy + sx]
                let r = Int((p >> 16) & 255), g = Int((p >> 8) & 255), b = Int(p & 255)
                let maxC = max(r, max(g, b)), minC = min(r, min(g, b)), sat = maxC - minC

                // 水系：Apple 浅色水体为清亮青蓝色（排除紫色地铁线 #94A4F8：g>=180 且 b-r>=24）
                if !minimal && b >= 180 && g >= 180 && b - r >= 24 && b >= g {
                    out[row + x] = 3
                }
                // 绿地/公园：G 明显高于 R 和 B（#C0E4A4 / #C0E89C）
                else if !minimal && g >= 175 && g - r >= 14 && g - b >= 14 {
                    out[row + x] = 2
                }
                // 0.16.2.239 道路：实测 iOS 17-27 Apple 浅色标准底图：
                // ① 支路纯白 (#FCFCFC-#FFFFFF，sat<=6)；
                // ② 主干道/高速为冷灰 (#DCE0E0 / #C8CCD4 / #A8ACB4，b>=r 且 sat<=18)；
                // ③ 欧美高饱和琥珀色高速 (b<=150 且 r-b>=85)；
                // 彻底排除暖米黄/浅桃色商业街区 (#FCF4DC / #F8E4D8 / #FCE4D0，均为 r>b+8 且 b>200)，消除街区道路反转。
                else if (r >= 250 && g >= 250 && b >= 250 && sat <= 6)
                    || (b >= r && r >= 120 && r <= 228 && sat <= 18)
                    || (r >= 235 && g >= 165 && g <= 222 && b <= 150 && r - b >= 85) {
                    out[row + x] = 1
                } else {
                    out[row + x] = 0
                }
            }
        }
        return out
    }

    private static func resampleRoofs(_ pixels: [UInt32], w: Int, h: Int, to n: Int) -> [UInt32] {
        if w == n && h == n { return pixels }
        var out = [UInt32](repeating: 0xFFF8F9FA, count: n * n)
        for y in 0..<n {
            let sy = min(h - 1, y * h / n) * w
            let row = y * n
            for x in 0..<n {
                out[row + x] = pixels[sy + min(w - 1, x * w / n)]
            }
        }
        return out
    }

    // MARK: - 自适应 16 色编码（原版 / 卫星图）

    private struct DetailLevel { let grid: Int; let mode: Int }
    private static let maxPacketBytes = 155_000
    private static let hardPacketBytes = 460_000
    private static let levels = [
        DetailLevel(grid: 800, mode: 1),
        DetailLevel(grid: 600, mode: 1),
        DetailLevel(grid: 600, mode: 2),
        DetailLevel(grid: 480, mode: 2),
        DetailLevel(grid: 400, mode: 2),
    ]

    /// 0.16.2.256：海外原版（样式 0）改为原生网格输出（800@3m → 600@4m → 480@5m → 400@6m），不再 expand 回 1200² 导致体积翻倍。
    private static func encodePaletteAdaptive(raw: (pixels: [UInt32], w: Int, h: Int),
                                              stripAppleText: Bool,
                                              frameId: Int, x0: Int, y0: Int, mmPerPx: Int,
                                              shouldCancel: () -> Bool) throws -> Data {
        let totalSpanMm = tilePx * mmPerPx
        let cleaned = stripAppleText ? eraseTextInpaint(raw.pixels, w: raw.w, h: raw.h) : raw.pixels
        var cachedGrid = 0
        var cachedQuant: (indices: [UInt8], palette: [Int])?
        var smallest: Data?
        for level in levels {
            if shouldCancel() { throw MapProcessingError.cancelled }
            let quant: (indices: [UInt8], palette: [Int])
            if level.grid == cachedGrid, let cached = cachedQuant {
                quant = cached
            } else {
                let grid = blockAverage(cleaned, w: raw.w, h: raw.h, to: level.grid)
                guard grid.count == level.grid * level.grid else { throw Fail("国外底图缩放失败") }
                quant = MapStyles.original(grid)
                cachedGrid = level.grid
                cachedQuant = quant
            }
            var idx = quant.indices
            if level.mode > 0 { idx = modeFilter(idx, size: level.grid, radius: level.mode) }
            let mm = totalSpanMm / level.grid
            let packet = MapGeo.encodeRaster(frameId: frameId, x0: x0, y0: y0,
                                             w: level.grid, h: level.grid, mmPerPx: mm,
                                             idx: idx, pal: quant.palette)
            if smallest == nil || packet.count < smallest!.count { smallest = packet }
            if packet.count <= maxPacketBytes, RasterPacket.valid(packet) { return packet }
        }
        if let smallest, smallest.count <= hardPacketBytes, RasterPacket.valid(smallest) { return smallest }
        throw Fail("国外底图压缩后过大（\(smallest?.count ?? 0) 字节）")
    }

    /// 0.16.2.194 方案 A（Apple 源道路保持型去字修补）：
    /// 检测嵌入式路名像素及其 1px 抗锯齿光晕后，用周围非文字背景/道路像素无缝填平。
    private static func eraseTextInpaint(_ pixels: [UInt32], w: Int, h: Int) -> [UInt32] {
        guard w > 8, h > 8, pixels.count == w * h else { return pixels }
        var lums = [UInt32](); lums.reserveCapacity(pixels.count / 16 + 1)
        var i = 0
        while i < pixels.count {
            let p = pixels[i]
            lums.append(((p >> 16) & 255) * 54 + ((p >> 8) & 255) * 183 + (p & 255) * 19)
            i += 16
        }
        lums.sort()
        let bg = lums[lums.count / 2]
        let threshold = bg * 62 / 100
        guard threshold > 0 else { return pixels }
        let n = pixels.count
        var mask = [Bool](repeating: false, count: n)
        var maskCount = 0
        for k in 0..<n {
            let p = pixels[k]
            let r = Int((p >> 16) & 255), g = Int((p >> 8) & 255), b = Int(p & 255)
            let lum = r * 54 + g * 183 + b * 19
            let sat = max(r, max(g, b)) - min(r, min(g, b))
            if lum < threshold && sat < 45 { mask[k] = true; maskCount += 1 }
        }
        guard maskCount > 0, maskCount * 4 < n else { return pixels }
        var dil = mask
        for y in 1..<(h - 1) {
            let row = y * w
            for x in 1..<(w - 1) {
                let k = row + x
                if !mask[k] && (mask[k - 1] || mask[k + 1] || mask[k - w] || mask[k + w]) {
                    dil[k] = true
                }
            }
        }
        var out = pixels
        let offsets = [(-4, 0), (4, 0), (0, -4), (0, 4), (-3, -3), (3, -3), (-3, 3), (3, 3), (-7, 0), (7, 0), (0, -7), (0, 7)]
        for y in 0..<h {
            let row = y * w
            for x in 0..<w {
                let k = row + x
                if !dil[k] { continue }
                var rs = 0, gs = 0, bs = 0, cnt = 0
                for (dx, dy) in offsets {
                    let nx = x + dx, ny = y + dy
                    if nx >= 0 && nx < w && ny >= 0 && ny < h {
                        let nk = ny * w + nx
                        if !dil[nk] {
                            let c = pixels[nk]
                            rs += Int((c >> 16) & 255); gs += Int((c >> 8) & 255); bs += Int(c & 255)
                            cnt += 1
                        }
                    }
                }
                if cnt > 0 {
                    out[k] = UInt32(0xFF00_0000) | (UInt32(rs / cnt) << 16) | (UInt32(gs / cnt) << 8) | UInt32(bs / cnt)
                }
            }
        }
        return out
    }

    private static func blockAverage(_ pixels: [UInt32], w: Int, h: Int, to n: Int) -> [UInt32] {
        guard w > 0, h > 0, n > 0, pixels.count == w * h else { return [] }
        var out = [UInt32](repeating: 0xFF00_0000, count: n * n)
        for y in 0..<n {
            let y0 = y * h / n, y1 = min(h, max(y0 + 1, (y + 1) * h / n))
            for x in 0..<n {
                let x0 = x * w / n, x1 = min(w, max(x0 + 1, (x + 1) * w / n))
                var r = 0, g = 0, b = 0, count = 0
                for yy in y0..<y1 {
                    let row = yy * w
                    for xx in x0..<x1 {
                        let p = pixels[row + xx]
                        r += Int((p >> 16) & 255); g += Int((p >> 8) & 255); b += Int(p & 255)
                        count += 1
                    }
                }
                if count == 0 { continue }
                out[y * n + x] = UInt32(0xFF00_0000)
                    | (UInt32(r / count) << 16)
                    | (UInt32(g / count) << 8)
                    | UInt32(b / count)
            }
        }
        return out
    }

    private static func modeFilter(_ idx: [UInt8], size: Int, radius r: Int) -> [UInt8] {
        guard r > 0, size > 2 * r, idx.count == size * size else { return idx }
        var out = idx
        var counts = [Int](repeating: 0, count: 16)
        for y in r..<(size - r) {
            for x in r..<(size - r) {
                for k in 0..<16 { counts[k] = 0 }
                for dy in -r...r {
                    let row = (y + dy) * size
                    for dx in -r...r { counts[Int(idx[row + x + dx] & 15)] += 1 }
                }
                let original = Int(idx[y * size + x] & 15)
                var best = original, bestCount = counts[original]
                for k in 0..<16 where counts[k] > bestCount { best = k; bestCount = counts[k] }
                out[y * size + x] = UInt8(best)
            }
        }
        return out
    }

    private static func expand(_ idx: [UInt8], from grid: Int, to size: Int) -> [UInt8] {
        guard grid > 0, idx.count == grid * grid else { return [] }
        if grid == size { return idx }
        var out = [UInt8](repeating: 0, count: size * size)
        for y in 0..<size {
            let row = min(grid - 1, y * grid / size) * grid
            let outRow = y * size
            for x in 0..<size {
                out[outRow + x] = idx[row + min(grid - 1, x * grid / size)]
            }
        }
        return out
    }

    // MARK: - Apple MKMapSnapshotter（系统 SDK 截图，免 key）

    private static func appleSnapshot(lat: Double, lng: Double, meters: Double,
                                      satellite: Bool, showsBuildings: Bool, forceLight: Bool,
                                      sizePx: Int, scale: CGFloat,
                                      shouldCancel: @escaping () -> Bool) throws -> (pixels: [UInt32], w: Int, h: Int) {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<(pixels: [UInt32], w: Int, h: Int), Error> = .failure(Fail("快照未完成"))
        DispatchQueue.main.async {
            guard !shouldCancel() else { sem.signal(); return }
            let opts = MKMapSnapshotter.Options()
            opts.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: lat, longitude: lng),
                                             latitudinalMeters: meters, longitudinalMeters: meters)
            opts.scale = scale
            opts.size = CGSize(width: sizePx, height: sizePx)
            opts.mapType = satellite ? .satellite : .standard
            opts.showsBuildings = showsBuildings
            opts.pointOfInterestFilter = .excludingAll
            if forceLight {
                opts.traitCollection = UITraitCollection(userInterfaceStyle: .light)
            }
            let snap = MKMapSnapshotter(options: opts)
            snap.start { snapshot, error in
                defer { sem.signal() }
                if let error = error { result = .failure(error); return }
                guard let image = snapshot?.image, let cg = image.cgImage else { result = .failure(Fail("Apple 快照无图像")); return }
                result = Result { try decodePixels(cg) }
            }
        }
        return try wait(sem, { result }, shouldCancel: shouldCancel, label: "Apple 快照", timeout: 15)
    }

    // MARK: - Google Static Maps（HTTP，支持锁屏后台预取）

    private enum GoogleMode {
        case roadmapClean
        case satellite
        case semantic
        case semanticWithBuildings
    }

    /// 0.16.2.208：海外卫星图专用编码器（对齐国内 TdtRaster.buildSat：3×3 平滑 + 16 色加权 K-Means，体积 ~45-70KB 清晰不糊）
    private static func encodeSatellite(raw: (pixels: [UInt32], w: Int, h: Int), n: Int,
                                        frameId: Int, x0: Int, y0: Int, mmPerPx: Int) -> Data {
        var R = [Int](repeating: 0, count: n * n), G = R, B = R
        let rw = raw.w, rh = raw.h
        for j in 0..<n {
            let y0s = min(rh - 1, j * rh / n)
            let y1s = min(rh - 1, max(y0s, ((j + 1) * rh / n) - 1))
            for i in 0..<n {
                let x0s = min(rw - 1, i * rw / n)
                let x1s = min(rw - 1, max(x0s, ((i + 1) * rw / n) - 1))
                let p0 = raw.pixels[y0s * rw + x0s]
                let p1 = raw.pixels[y0s * rw + x1s]
                let p2 = raw.pixels[y1s * rw + x0s]
                let p3 = raw.pixels[y1s * rw + x1s]
                let r = Int((p0 >> 16) & 255) + Int((p1 >> 16) & 255) + Int((p2 >> 16) & 255) + Int((p3 >> 16) & 255)
                let g = Int((p0 >> 8) & 255) + Int((p1 >> 8) & 255) + Int((p2 >> 8) & 255) + Int((p3 >> 8) & 255)
                let b = Int(p0 & 255) + Int(p1 & 255) + Int(p2 & 255) + Int(p3 & 255)
                R[j * n + i] = r / 4; G[j * n + i] = g / 4; B[j * n + i] = b / 4
            }
        }
        func blur(_ a: [Int]) -> [Int] {
            var o = [Int](repeating: 0, count: n * n)
            for j in 0..<n {
                for i in 0..<n {
                    var sum = 0, cnt = 0
                    for dj in -1...1 {
                        let jj = j + dj; if jj < 0 || jj >= n { continue }
                        for di in -1...1 {
                            let ii = i + di; if ii < 0 || ii >= n { continue }
                            sum += a[jj * n + ii]; cnt += 1
                        }
                    }
                    o[j * n + i] = sum / max(1, cnt)
                }
            }
            return o
        }
        let r1 = blur(R), g1 = blur(G), b1 = blur(B)
        let total = n * n
        let stride = max(1, total / 6000)
        var sIdx: [Int] = []
        sIdx.reserveCapacity(6000)
        var idxCur = 0
        while idxCur < total { sIdx.append(idxCur); idxCur += stride }
        let sorted = sIdx.sorted { r1[$0] * 3 + g1[$0] * 6 + b1[$0] < r1[$1] * 3 + g1[$1] * 6 + b1[$1] }
        let K = 16
        let S = sorted.count
        var cr = (0..<K).map { Double(r1[sorted[min(S - 1, ($0 * 2 + 1) * S / (2 * K))]]) }
        var cg = (0..<K).map { Double(g1[sorted[min(S - 1, ($0 * 2 + 1) * S / (2 * K))]]) }
        var cb = (0..<K).map { Double(b1[sorted[min(S - 1, ($0 * 2 + 1) * S / (2 * K))]]) }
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
            var sr = [Double](repeating: 0, count: K), sg = sr, sb = sr
            var sc = [Int](repeating: 0, count: K)
            for p in sIdx {
                let k = nearest(r1[p], g1[p], b1[p])
                sr[k] += Double(r1[p]); sg[k] += Double(g1[p]); sb[k] += Double(b1[p]); sc[k] += 1
            }
            for k in 0..<K where sc[k] > 0 { cr[k] = sr[k] / Double(sc[k]); cg[k] = sg[k] / Double(sc[k]); cb[k] = sb[k] / Double(sc[k]) }
        }
        let outIdx = (0..<total).map { p in UInt8(nearest(r1[p], g1[p], b1[p])) }
        let pal = (0..<K).map { k -> Int in
            let r = min(255, max(0, Int(cr[k].rounded())))
            let g = min(255, max(0, Int(cg[k].rounded())))
            let b = min(255, max(0, Int(cb[k].rounded())))
            return ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)
        }
        return MapGeo.encodeRaster(frameId: frameId, x0: x0, y0: y0, w: n, h: n, mmPerPx: mmPerPx, idx: outIdx, pal: pal)
    }

    private static func googleStatic(lat: Double, lng: Double, meters: Double, mode: GoogleMode,
                                     shouldCancel: @escaping () -> Bool) throws -> (pixels: [UInt32], w: Int, h: Int) {
        // 0.16.2.208：取 floor(z) 保证静态图实际覆盖 >= meters，再精确居中裁出 meters×meters 窗口，
        // 彻底消除不同纬度整数 zoom 偏差导致的罪恶都市/GTA6/卫星图比例错位与路线偏移。
        let cosLat = max(0.2, cos(lat * .pi / 180.0))
        let target = meters / 640.0
        let zExact = log2(156543.03392 * cosLat / max(0.001, target))
        let zoom = Int(max(1, min(20, floor(zExact))))
        let raw = try googleStaticZoom(lat: lat, lng: lng, zoom: zoom, mode: mode, shouldCancel: shouldCancel)
        let actualMeters = (156543.03392 * cosLat / Double(1 << zoom)) * 640.0
        let frac = min(1.0, max(0.25, meters / max(1.0, actualMeters)))
        if frac >= 0.985 { return raw }
        let cw = max(32, Int((Double(raw.w) * frac).rounded()))
        let ch = max(32, Int((Double(raw.h) * frac).rounded()))
        let ox = (raw.w - cw) / 2
        let oy = (raw.h - ch) / 2
        var cropped = [UInt32](repeating: 0, count: cw * ch)
        for y in 0..<ch {
            let srcOff = (oy + y) * raw.w + ox
            let dstOff = y * cw
            for x in 0..<cw { cropped[dstOff + x] = raw.pixels[srcOff + x] }
        }
        return (cropped, cw, ch)
    }

    private static func googleStaticZoom(lat: Double, lng: Double, zoom: Int, mode: GoogleMode,
                                         shouldCancel: @escaping () -> Bool) throws -> (pixels: [UInt32], w: Int, h: Int) {
        let key = Settings.shared.googleKeyInUse
        guard !key.isEmpty else { throw Fail("请先填写 Google Maps API Key") }
        var comp = URLComponents(string: "https://maps.googleapis.com/maps/api/staticmap")!
        var items: [URLQueryItem] = [
            .init(name: "center", value: "\(lat),\(lng)"),
            .init(name: "zoom", value: "\(zoom)"),
            .init(name: "size", value: "640x640"),
            .init(name: "maptype", value: mode == .satellite ? "satellite" : "roadmap"),
            .init(name: "scale", value: "2"),
        ]
        switch mode {
        case .roadmapClean:
            items.append(.init(name: "style", value: "feature:all|element:labels|visibility:off"))
        case .satellite:
            items.append(.init(name: "style", value: "feature:all|element:labels|visibility:off"))
        case .semantic, .semanticWithBuildings:
            items.append(contentsOf: [
                .init(name: "style", value: "feature:all|element:labels|visibility:off"),
                .init(name: "style", value: "feature:landscape|element:geometry|color:0xe8e8e8"),
                .init(name: "style", value: "feature:poi|element:geometry|color:0xe8e8e8"),
                .init(name: "style", value: "feature:poi.park|element:geometry|color:0x22cc44"),
                .init(name: "style", value: "feature:landscape.natural|element:geometry|color:0x22cc44"),
                .init(name: "style", value: "feature:water|element:geometry|color:0x2266ff"),
                .init(name: "style", value: "feature:road|element:geometry.fill|color:0xffffff"),
                .init(name: "style", value: "feature:road|element:geometry.stroke|visibility:off"),
                .init(name: "style", value: "feature:transit|visibility:off"),
            ])
            if mode == .semanticWithBuildings {
                // Google Static Maps API v2 仅支持 `landscape.man_made`（不支持 `.building` 子类）
                items.append(.init(name: "style", value: "feature:landscape.man_made|element:geometry.fill|color:0xff00ff"))
                items.append(.init(name: "style", value: "feature:landscape.man_made|element:geometry.stroke|color:0xe8e8e8|weight:1"))
            }
        }
        items.append(.init(name: "key", value: key))
        comp.queryItems = items
        guard let url = comp.url else { throw Fail("Google 静态图地址无效") }
        var req = URLRequest(url: url); req.timeoutInterval = 20
        let data = try fetchSync(req, shouldCancel: shouldCancel)
        guard let image = UIImage(data: data), let cg = image.cgImage else {
            throw Fail("Google 静态图无图像（检查 Key 是否启用 Static Maps API）")
        }
        return try decodePixels(cg)
    }

    private static func fetchSync(_ req: URLRequest, shouldCancel: @escaping () -> Bool) throws -> Data {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<Data, Error> = .failure(Fail("下载未完成"))
        URLSession.shared.dataTask(with: req) { data, response, error in
            defer { sem.signal() }
            if let error = error { result = .failure(error); return }
            let http = response as? HTTPURLResponse
            guard http?.statusCode == 200, let data else {
                let code = http?.statusCode ?? 0
                let body = data.flatMap { String(data: $0, encoding: .utf8) }?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let detail = body.isEmpty ? "" : "：" + String(body.prefix(180))
                result = .failure(Fail("Google 静态图 HTTP \(code)\(detail)"))
                return
            }
            result = .success(data)
        }.resume()
        return try wait(sem, { result }, shouldCancel: shouldCancel, label: "Google 静态图")
    }

    private static func wait<T>(_ sem: DispatchSemaphore, _ get: @escaping () -> Result<T, Error>,
                                shouldCancel: @escaping () -> Bool, label: String,
                                timeout: Double = 30) throws -> T {
        var elapsed = 0.0
        while sem.wait(timeout: .now() + 0.15) == .timedOut {
            if shouldCancel() { throw MapProcessingError.cancelled }
            elapsed += 0.15
            if elapsed > timeout { throw Fail("\(label)超时") }
        }
        return try get().get()
    }

    private static func googleZoom(for meters: Double, lat: Double) -> Int {
        let target = meters / 640.0
        let z = log2(156543.03392 * cos(lat * .pi / 180) / max(0.001, target))
        return Int(max(1, min(21, z.rounded())))
    }

    // MARK: - 像素解码

    private static func decodePixels(_ cg: CGImage) throws -> (pixels: [UInt32], w: Int, h: Int) {
        let w = cg.width, h = cg.height
        guard w > 0, h > 0, w <= 4096, h <= 4096 else { throw Fail("快照尺寸异常 \(w)x\(h)") }
        var pixels = [UInt32](repeating: 0, count: w * h)
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw Fail("快照像素解码失败") }
        return (pixels, w, h)
    }
}
