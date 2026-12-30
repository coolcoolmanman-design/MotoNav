import SwiftUI
import UIKit
import CoreLocation
import ObjectiveC

/// A separate north-up map renderer. It never changes the route preview/navigation camera.
final class AmapCaptureHost: NSObject {
    static let shared = AmapCaptureHost()
    struct Shot {
        let pixels: [UInt32], withoutBuildings: [UInt32]?, width: Int, height: Int
        let left: Double, top: Double, right: Double, bottom: Double
        let north: Double, south: Double
    }
    private weak var container: UIView?
    private var map: MAMapView?
    private var serial = 0
    private var pending: ((Result<Shot, Error>) -> Void)?
    private var started = Date.distantPast
    private var reference: [UInt32]?
    private var referenceProjection: [Double]?
    private var emptyBuildingChecks = 0
    private var timer: Timer?
    private var observer: NSObjectProtocol?
    private var satelliteCapture=false
    private var mpp: Double { 2.0 } // 0.16.2.248：卫星图与普通底图统一 2.0 m/px 高清采样

    func attach(_ view: UIView) {
        container = view
        #if DEBUG
        MapCaptureCheck.startIfRequested()
        #endif
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.cancel() }
        }
    }
    func detach(_ view: UIView) {
        if container === view { cancel(); map?.removeFromSuperview(); map = nil; container = nil }
    }
    private func ensureMap(size: CGFloat) throws -> MAMapView {
        guard UIApplication.shared.applicationState == .active, let view = container, view.window != nil else {
            throw MapProcessingError.invalid("高德截图需保持 App 在前台；后台使用已离线的地图")
        }
        guard !Settings.shared.amapKeyInUse.isEmpty else { throw MapProcessingError.invalid("请先填写高德 iOS Key") }
        let m: MAMapView
        if let existing = map { m = existing } else {
            m = MAMapView(frame: CGRect(x: 0, y: 0, width: size, height: size))
            m.contentScaleFactor = 1; m.layer.contentsScale = 1
            m.mapType = .standard
            m.isShowsLabels = false; m.isShowsBuildings = false; m.isShowsIndoorMap = false
            m.showsUserLocation = false; m.isShowTraffic = false; m.showsCompass = false; m.showsScale = false
            m.isZoomEnabled = false; m.isScrollEnabled = false; m.isRotateEnabled = false; m.isRotateCameraEnabled = false
            m.isAccessibilityElement = false; m.accessibilityElementsHidden = true
            class_addProtocol(AmapCaptureHost.self, MAMapViewDelegate.self)
            m.delegate = (self as AnyObject) as? MAMapViewDelegate
            view.addSubview(m); map = m
        }
        m.transform = .identity
        m.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        m.center = CGPoint(x: size / 2, y: size / 2)
        // GLKit uses the displayed geometry for its drawable. A one-point transform produces
        // transparent snapshots even when the SDK reports state=1. Keep actual render geometry.
        m.layoutIfNeeded()
        m.renderringDisabled = false
        m.isAllowDecreaseFrame = false
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--map-capture-check"),
           !ProcessInfo.processInfo.arguments.contains("--map-capture-hidden"), let window = view.window {
            window.addSubview(m)
            m.frame = CGRect(x: 0, y: 0, width: size, height: size)
        }
        #endif
        return m
    }
    @objc(mapViewDidFailLoadingMap:withError:)
    func mapLoadFailed(_ map: MAMapView, error: NSError) {
        finish(.failure(MapProcessingError.invalid("高德地图加载失败：\(error.domain) \(error.code)")))
    }
    func capture(_ frame: MapGeo.Frame, x: Int, y: Int, size n: Int, satellite: Bool = false, style: Int = 1, completion: @escaping (Result<Shot, Error>) -> Void) {
        precondition(Thread.isMainThread)
        guard pending == nil else { completion(.failure(MapProcessingError.invalid("高德截图正在处理上一块"))); return }
        // 3D 底图正在取图：同一张 MAMapView 不能同时改尺寸/复位相机，
        // 否则透视帧会变成空白，shotPersp 一直重试到超时。
        guard perspPending == nil, m04Pending == nil else { completion(.failure(MapProcessingError.invalid("高德正在取 3D 底图"))); return }
        do {
            let m = try ensureMap(size: CGFloat(AmapCapturePolicy.renderSize(for: n)))
            satelliteCapture=satellite
            m.mapType = satellite ? .satellite : .standard
            // 0.16.2.259：国内原版(#0)强制关闭底图糊字/室内图/路况（配 RouteMapCache gen=3 彻底清除历史带字缓存）
            m.isShowsLabels = false
            m.isShowsIndoorMap = false
            m.isShowTraffic = false
            pending = completion; reference = nil; referenceProjection = nil; emptyBuildingChecks = 0; started = Date(); serial += 1
            let id = serial
            m.isShowsBuildings = false; m.rotationDegree = 0; m.cameraDegree = n == 600 ? 0.05 : 0
            let margin = n == 600 ? 20.0 : 100.0
            let north = frame.lat(Double(y) + margin), south = frame.lat(Double(y) - Double(n)*self.mpp - margin)
            let west = frame.lng(Double(x) - margin), east = frame.lng(Double(x) + Double(n)*self.mpp + margin)
            let nw = MAMapPointForCoordinate(CLLocationCoordinate2D(latitude: north, longitude: west))
            let se = MAMapPointForCoordinate(CLLocationCoordinate2D(latitude: south, longitude: east))
            let rect = MAMapRectMake(min(nw.x, se.x), min(nw.y, se.y), abs(se.x - nw.x), abs(se.y - nw.y))
            // The SDK's internal viewport catches up on a render tick after UIView resizing.
            // Fitting immediately uses the old 720-point viewport and drops building zoom below 17.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                guard self.serial == id, self.pending != nil else { return }
                m.isShowsLabels = false
                m.isShowsIndoorMap = false
                m.setVisibleMapRect(rect, animated: false)
                m.cameraDegree = n == 600 ? 0.05 : 0
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.snapshot(id, frame: frame, x: x, y: y, n: n) }
            }
            timer = Timer.scheduledTimer(withTimeInterval: n == 600 ? 24 : 40, repeats: false) { [weak self] _ in
                guard let self = self, self.serial == id else { return }
                self.finish(.failure(MapProcessingError.invalid("高德取图超时，保留已有地图")))
            }
        } catch { completion(.failure(error)) }
    }
    private func snapshot(_ id: Int, frame: MapGeo.Frame, x: Int, y: Int, n: Int) {
        guard serial == id, pending != nil, let m = map else { return }
        guard UIApplication.shared.applicationState == .active else { cancel(); return }
        m.takeSnapshot(in: m.bounds, timeoutInterval: 3) { [weak self] image, state in
            DispatchQueue.main.async {
                guard let self = self, self.serial == id, self.pending != nil else { return }
                guard state == 1, let cg = image?.cgImage else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.snapshot(id, frame: frame, x: x, y: y, n: n) }; return
                }
                #if DEBUG
                MapCaptureCheck.record(image: image, map: m, tile: n, buildings: self.reference != nil)
                #endif
                do {
                    let width = min(cg.width, 2880), height = min(cg.height, 2880)
                    guard width <= 5000, height <= 5000, width > 0, height > 0,
                          abs(m.rotationDegree) < 0.1, abs(m.cameraDegree) < 0.1 else { throw MapProcessingError.invalid("高德截图尺寸或方向异常") }
                    if n == 600, m.zoomLevel < 17 { throw MapProcessingError.invalid("建筑取图缩放级别不足") }
                    let north = frame.lat(Double(y)), south = frame.lat(Double(y) - Double(n)*self.mpp)
                    let tl = m.convert(CLLocationCoordinate2D(latitude: north, longitude: frame.lng(Double(x))), toPointTo: m)
                    let tr = m.convert(CLLocationCoordinate2D(latitude: north, longitude: frame.lng(Double(x) + Double(n)*self.mpp)), toPointTo: m)
                    let bl = m.convert(CLLocationCoordinate2D(latitude: south, longitude: frame.lng(Double(x))), toPointTo: m)
                    let br = m.convert(CLLocationCoordinate2D(latitude: south, longitude: frame.lng(Double(x) + Double(n)*self.mpp)), toPointTo: m)
                    let sx = Double(width) / Double(m.bounds.width), sy = Double(height) / Double(m.bounds.height)
                    guard abs(tl.y - tr.y) * sy <= 2, abs(tl.x - bl.x) * sx <= 2,
                          abs(bl.y - br.y) * sy <= 2, abs(tr.x - br.x) * sx <= 2,
                          Double(tr.x - tl.x) * sx >= Double(n - 2), Double(bl.y - tl.y) * sy >= Double(n - 2) else { throw MapProcessingError.invalid("高德截图投影未对齐或精度不足") }
                    var pixels = [UInt32](repeating: 0, count: width * height)
                    let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
                        guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
                        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height)); return true
                    }
                    guard ok else { throw MapProcessingError.invalid("高德截图像素解码失败") }
                    // SDK state=1 can precede the first GPU frame. Do not publish a transparent image.
                    if stride(from: 0, to: pixels.count, by: 97).contains(where: { pixels[$0] >> 24 < 250 }) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.snapshot(id, frame: frame, x: x, y: y, n: n) }; return
                    }
                    let projection = [Double(tl.x) * sx, Double(tl.y) * sy, Double(tr.x) * sx, Double(bl.y) * sy]
                    // Both shots share exactly the same camera. Only the SDK building layer changes.
                    if n == 600, self.reference == nil {
                        self.reference = pixels; self.referenceProjection = projection; m.isShowsBuildings = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.snapshot(id, frame: frame, x: x, y: y, n: n) }; return
                    }
                    if n == 600, let reference = self.reference {
                        guard reference.count == pixels.count, let original = self.referenceProjection, AmapCapturePolicy.aligned(original, projection) else { throw MapProcessingError.invalid("建筑两次截图尺寸或相机发生变化") }
                        let changed = zip(reference, pixels).contains { pair in
                            AmapBuildings.colorDifference(pair.0, pair.1) >= 4
                        }
                        if !changed && self.emptyBuildingChecks < 2 {
                            self.emptyBuildingChecks += 1
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.snapshot(id, frame: frame, x: x, y: y, n: n) }; return
                        }
                    }
                    self.finish(.success(Shot(pixels: pixels, withoutBuildings: self.reference, width: width, height: height,
                                             left: Double(tl.x) * sx, top: Double(tl.y) * sy, right: Double(tr.x) * sx, bottom: Double(bl.y) * sy, north: north, south: south)))
                } catch { self.finish(.failure(error)) }
            }
        }
    }
    private func finish(_ result: Result<Shot, Error>) {
        guard let done = pending else { return }
        pending = nil; serial += 1; reference = nil; referenceProjection = nil; timer?.invalidate(); timer = nil
        if UIApplication.shared.applicationState == .active { map?.isShowsBuildings = false }
        map?.renderringDisabled = true; map?.isAllowDecreaseFrame = true
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--map-capture-check"), let m = map, let view = container { view.addSubview(m) }
        #endif
        done(result)
    }
    func cancel() {
        if perspPending != nil { finishPersp(.failure(MapProcessingError.cancelled)) }
        if m04Pending != nil { finishM04(.failure(MapProcessingError.cancelled)) }
        finish(.failure(MapProcessingError.cancelled))
    }

    // MARK: - 原生 3D 底图（P3D，bulk type 13）
    //
    // 让高德按俯仰角直接渲染一帧带透视的鸟瞰图（楼块、侧面、立交桥都由高德画），
    // 同时把「地面距离 → 画布行 / 每列多少毫米」这张查找表一起算好。
    // 固件每屏行查一次表就能把画布贴到屏幕上（不再做楼块挤出、逐像素透视除法）。
    //
    // 相机中心比车后移 `back` 米：固件里车后那 1/4 屏（y > t3dPy）距离是负的，
    // 只有画布覆盖到车后，底部才不会被判成「太近」而涂成地面色。
    struct PerspShot {
        let pixels: [UInt32]
        let width: Int, height: Int
        let bearing: Double, pitch: Double
        let dMin: Int, dMax: Int
        let lut: [Persp3DPacket.LUTPoint]
        let zoom: Double
    }
    private struct PerspJob {
        let id: Int
        let frame: MapGeo.Frame
        let cx: Double, cy: Double                 // 相机中心世界坐标（米）
        let anchorX: Double, anchorY: Double       // 固件用的锚点（车的位置，取整）
        let bearing: Double, pitch: Double, zoom: Double
        let back: Double
        let size: Int
        let lutN: Int
        var flipped: Bool
    }
    /// 高德 rotationDegree 的正负约定：0 表示还没标定，-1 = rotationDegree 给 -bearing，+1 = 给 bearing。
    private static var perspRotationSign = 0
    private var perspJob: PerspJob?
    private var perspPending: ((Result<PerspShot, Error>) -> Void)?

    /// 取一帧透视底图 + LUT。`ax/ay` 是世界坐标（米，和 `#p` 同一坐标系），`bearing` 是行进朝向。
    func capturePersp(frame f: MapGeo.Frame, ax: Double, ay: Double, bearing: Double, pitch: Double,
                      back: Double = 150, size n: Int = 466, lutN: Int = 64,
                      completion: @escaping (Result<PerspShot, Error>) -> Void) {
        precondition(Thread.isMainThread)
        guard perspPending == nil else {
            completion(.failure(MapProcessingError.invalid("高德正在取上一块地图")))
            return
        }
        // 3D 底图优先：瓦片截图会改同一张 MAMapView 的尺寸并把相机复位成俯视，
        // 正在跑的瓦片任务必须先让出来，否则透视帧永远拍不到。
        if pending != nil { finish(.failure(MapProcessingError.cancelled)) }
        do {
            // 视野比屏幕大 1.6 倍：屏幕边缘和车后的区域才能被高德画面覆盖，否则会大片雾色
            _ = try ensureMap(size: CGFloat(n) * 1.6)
            guard let m = map else { throw MapProcessingError.invalid("高德底图未创建") }
            satelliteCapture = false
            m.mapType = .standard
            m.isShowsLabels = false
            m.isShowsIndoorMap = false
            m.showsUserLocation = false
            m.isShowTraffic = false
            serial += 1
            let axr = ax.rounded(), ayr = ay.rounded()
            let rad = bearing * Double.pi / 180
            let cx = axr - sin(rad) * back, cy = ayr - cos(rad) * back
            let job = PerspJob(id: serial, frame: f, cx: cx, cy: cy, anchorX: axr, anchorY: ayr,
                               bearing: bearing, pitch: max(15, min(55, pitch)), zoom: 17.2,
                               back: back, size: n, lutN: max(8, min(64, lutN)), flipped: false)
            perspPending = completion
            perspJob = job
            started = Date()
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 22, repeats: false) { [weak self] _ in
                guard let self = self, self.perspJob?.id == job.id else { return }
                self.finishPersp(.failure(MapProcessingError.invalid("高德 3D 取图超时，保留已有底图")))
            }
            applyPerspCamera(job)
        } catch {
            perspPending = nil; perspJob = nil
            completion(.failure(error))
        }
    }

    private static func perspRotation(for bearing: Double) -> CGFloat {
        let sign = perspRotationSign == 0 ? -1 : perspRotationSign
        var r = (sign > 0 ? bearing : -bearing).truncatingRemainder(dividingBy: 360)
        if r < 0 { r += 360 }
        return CGFloat(r)
    }

    private func applyPerspCamera(_ job: PerspJob) {
        guard perspJob?.id == job.id, let m = map else { return }
        m.isShowsBuildings = true
        m.centerCoordinate = CLLocationCoordinate2D(latitude: job.frame.lat(job.cy), longitude: job.frame.lng(job.cx))
        m.setZoomLevel(CGFloat(job.zoom), animated: false)
        m.cameraDegree = CGFloat(job.pitch)
        m.rotationDegree = Self.perspRotation(for: job.bearing)
        // SDK 的相机会在一次渲染节拍后才真正生效，投影查询要等这一拍。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in self?.verifyPersp(job) }
    }

    /// 投影查询某个「相机前方多少米 / 右侧多少米」的地面点。z 不参与，只用平面坐标。
    private func perspPoint(_ job: PerspJob, camDistance: Double, lateral: Double) -> CGPoint? {
        guard let m = map else { return nil }
        let rad = job.bearing * Double.pi / 180
        let north = camDistance * cos(rad) - lateral * sin(rad)
        let east = camDistance * sin(rad) + lateral * cos(rad)
        let coord = CLLocationCoordinate2D(latitude: job.frame.lat(job.cy + north), longitude: job.frame.lng(job.cx + east))
        return m.convert(coord, toPointTo: m)
    }

    private func verifyPersp(_ job: PerspJob) {
        guard perspJob?.id == job.id, let m = map else { return }
        m.cameraDegree = CGFloat(job.pitch)
        m.rotationDegree = Self.perspRotation(for: job.bearing)
        let mid = CGPoint(x: m.bounds.midX, y: m.bounds.midY)
        guard let ahead = perspPoint(job, camDistance: 120, lateral: 0),
              let right = perspPoint(job, camDistance: 60, lateral: 40) else {
            finishPersp(.failure(MapProcessingError.invalid("高德 3D 投影不可用")))
            return
        }
        let up = ahead.y < mid.y - 4          // 前方在地平线（屏幕上方）
        let east = right.x > mid.x + 4        // 右侧在右
        if up && east {
            if Self.perspRotationSign == 0 { Self.perspRotationSign = -1 }
            shotPersp(job)
            return
        }
        if !job.flipped {
            // 朝向约定反了：翻一次再验，成功后记住这个符号，后面每帧不再试错。
            Self.perspRotationSign = Self.perspRotationSign == 1 ? -1 : 1
            var flipped = job
            flipped.flipped = true
            perspJob = flipped
            m.rotationDegree = Self.perspRotation(for: job.bearing)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in self?.verifyPersp(flipped) }
            return
        }
        finishPersp(.failure(MapProcessingError.invalid("高德 3D 朝向标定失败")))
    }

    /// musicA.168 屏幕直出：固件几何（车在 CX、地平线 PY、透视常数 D、缩放 p3dScale）逐屏像素反推地面点，
    /// 再把地面点用 convert 投影到高德画面，直接取像素。楼块、路网都是高德画的位置，固件不再重采样。
    static let p3dScale = 0.6          // px/m，导航期间固件 viewScale 冻结到它
    static let p3dOut = 233            // 屏幕 466px 的一半；固件 2× 最近邻放大
    static let p3dFog: UInt32 = 0xFFFF00FF   // 高德未覆盖：编码成索引 15，固件画地面底色
    /// 样式18 语义帧锚点：车在 warpPersp 输出图（p3dOut×p3dOut）里的像素位置，以及该处每输出像素的地面毫米数。
    /// 由 warpPersp 的几何（cx=p3dOut、py=330、sc=p3dScale）推出：列 = p3dOut/2，行 = (330-1)/2 ≈ 164；
    /// 输出 1 像素 = 屏幕 2 像素（固件 2× 上屏），锚点处地面各向同性 → 2·1000/sc 毫米。
    static let perspCarOutX = p3dOut / 2
    static let perspCarOutY = 164
    static let perspMmPerOutPx = Int((2000.0 / p3dScale).rounded())

    private func shotPersp(_ job: PerspJob) {
        guard perspJob?.id == job.id, let m = map else { return }
        guard UIApplication.shared.applicationState == .active else { cancel(); return }
        m.takeSnapshot(in: m.bounds, timeoutInterval: 3) { [weak self] image, state in
            DispatchQueue.main.async {
                guard let self = self, self.perspJob?.id == job.id, self.perspPending != nil else { return }
                // 画面一直没就绪就别等 22s 定时器，快速失败，让下一帧重试
                if Date().timeIntervalSince(self.started) > 9 {
                    self.finishPersp(.failure(MapProcessingError.invalid("高德 3D 画面一直未就绪")))
                    return
                }
                guard state == 1, let cg = image?.cgImage, let decoded = Self.decodePersp(cg) else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.shotPersp(job) }
                    return
                }
                // 不要要求整张快照全不透明：1.6× 视野 + 46° 俯视时，上方会有地图未覆盖的透明区。
                // warpPersp 已逐像素把透明点留成雾色，这里再全局检查会让取图永远重试到超时。
                let screen = self.warpPersp(job, m: m, pixels: decoded.pixels, width: decoded.width, height: decoded.height)
                let side = Self.p3dOut
                self.finishPersp(.success(PerspShot(pixels: screen, width: side, height: side,
                                                    bearing: job.bearing, pitch: job.pitch, dMin: 2, dMax: 100,
                                                    lut: [Persp3DPacket.LUTPoint(v: 0, mm: 1), Persp3DPacket.LUTPoint(v: 0, mm: 1)],
                                                    zoom: Double(m.zoomLevel))))
            }
        }
    }

    /// 生成 233×233 屏幕图（ARGB）。每行只投影 3 个地面点（左/中/右），列之间线性插值，开销约 700 次 convert。
    private func warpPersp(_ job: PerspJob, m: MAMapView, pixels: [UInt32], width: Int, height: Int) -> [UInt32] {
        let side = Self.p3dOut
        let cx = Double(side), py = 330.0, d = 240.0, edge = 0.965, sc = Self.p3dScale
        let sx = Double(width) / Double(m.bounds.width), sy = Double(height) / Double(m.bounds.height)
        let rad = job.bearing * Double.pi / 180, sb = sin(rad), cb = cos(rad)
        var out = [UInt32](repeating: Self.p3dFog, count: side * side)
        let ax = Double(job.anchorX), ay = Double(job.anchorY)
        for j in 0..<side {
            let y = Double(2 * j) + 1
            let s = (py - y) / d
            if s >= edge { continue }
            let ss = max(s, -2.0)
            let uc = d * ss / (1 - ss) / sc            // 车前方米数（负 = 车后）
            let latM = (1 / sc) / (1 - ss)             // 屏幕横向 米/像素
            var p: [CGPoint] = []
            for xs in [0.0, cx, 2 * cx] {
                let lat = (xs - cx) * latM              // 右为正
                let north = uc * cb - lat * sb, east = uc * sb + lat * cb
                let coord = CLLocationCoordinate2D(latitude: job.frame.lat(ay + north), longitude: job.frame.lng(ax + east))
                p.append(m.convert(coord, toPointTo: m))
            }
            for i in 0..<side {
                let x = Double(2 * i) + 1
                let q: CGPoint
                if x <= cx {
                    let t = x / cx
                    q = CGPoint(x: p[0].x + (p[1].x - p[0].x) * CGFloat(t), y: p[0].y + (p[1].y - p[0].y) * CGFloat(t))
                } else {
                    let t = (x - cx) / cx
                    q = CGPoint(x: p[1].x + (p[2].x - p[1].x) * CGFloat(t), y: p[1].y + (p[2].y - p[1].y) * CGFloat(t))
                }
                let ix = Double(q.x) * sx, iy = Double(q.y) * sy
                guard ix.isFinite, iy.isFinite, ix >= 0, iy >= 0, ix < Double(width), iy < Double(height) else { continue }
                let c = pixels[Int(iy) * width + Int(ix)]
                if c >> 24 < 250 { continue }
                out[j * side + i] = c
            }
        }
        return out
    }

    /// P3D 单边上限 1024（固件 P3D_MAX_W/H）。takeSnapshot 回来的是 448pt × 3x = 1344px，
    /// 不缩就会被 Persp3DPacket.encode 直接丢掉，界面只留一句「3D 底图打包失败」。
    /// 640 已经比屏幕（466px）宽，再大只是多花几秒蓝牙。
    static let perspMaxSide = 640

    private static func decodePersp(_ cg: CGImage) -> (pixels: [UInt32], width: Int, height: Int)? {
        let longSide = max(cg.width, cg.height)
        let k = longSide > perspMaxSide ? Double(perspMaxSide) / Double(longSide) : 1
        let width = max(16, Int((Double(cg.width) * k).rounded()))
        let height = max(16, Int((Double(cg.height) * k).rounded()))
        guard width > 8, height > 8 else { return nil }
        var pixels = [UInt32](repeating: 0, count: width * height)
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? (pixels, width, height) : nil
    }

    private func finishPersp(_ result: Result<PerspShot, Error>) {
        guard let done = perspPending else { return }
        perspPending = nil; perspJob = nil; serial += 1
        timer?.invalidate(); timer = nil
        map?.isShowsBuildings = false
        map?.renderringDisabled = true; map?.isAllowDecreaseFrame = true
        done(result)
    }

    // MARK: - 完整移植 S3-Gate M04 原生 1:1 3D 语义双截图（A7：关楼/开楼同相机差分，零 warpPersp）

    struct M04Shot {
        let plain: [UInt32]
        let withBuildings: [UInt32]
        let width: Int, height: Int
        let au: Int, av: Int
        let mmX: Int, mmY: Int
        let bearing: Double, pitch: Double, zoom: Double
    }

    private struct M04Job {
        let id: Int
        let frame: MapGeo.Frame
        let ax: Double, ay: Double
        let bearing: Double
        let targetMpp: Double
        let centerForward: Double
        var zoom: Double
        var flipped: Bool
        var plainPixels: [UInt32]?
        var au: Int, av: Int
        var mmX: Int, mmY: Int
        var calibTries: Int
        var deadline: Date? = nil   // 0.16.2.233：移动中取图硬截止
    }

    static let m04Side = 530                 // 466 + 2 * MARGIN(32)，与 S3-Gate FullColor.geo 一致
    static let m04TargetMpp = 0.65           // 样式18：0.65 m/px（345m×345m 原生 1:1 覆盖）
    static let m04GlassTargetMpp = 0.9       // 0.16.2.179：样式16/17 路网锐度折中 0.9 m/px（约 477m×477m，较 1.45 路网显著变清晰）
    static let m04Tilt = 18.0                // 0.16.2.177：18° 微倾立体视角（保留清晰 3D 屋顶与侧墙，远近透视比压至 1.06×，基本消除换帧放大跳变）
    private static var m04CachedZoomNarrow = 17.9
    private static var m04CachedZoomWide = 17.40
    private var m04Job: M04Job?
    private var m04Pending: ((Result<M04Shot, Error>) -> Void)?

    func captureM04(frame f: MapGeo.Frame, ax: Double, ay: Double, bearing: Double,
                    targetMpp: Double = m04TargetMpp, centerForward: Double = 55.0,
                    deadline: Date? = nil,   // 0.16.2.233 移动中硬截止
                    completion: @escaping (Result<M04Shot, Error>) -> Void) {
        precondition(Thread.isMainThread)
        guard m04Pending == nil, perspPending == nil else {
            completion(.failure(MapProcessingError.invalid("高德正在取上一帧 M04 底图")))
            return
        }
        if pending != nil { finish(.failure(MapProcessingError.cancelled)) }
        do {
            let side = Self.m04Side
            _ = try ensureMap(size: CGFloat(side))
            guard let m = map else { throw MapProcessingError.invalid("高德底图未创建") }
            satelliteCapture = false
            m.mapType = .standard
            m.isShowsLabels = false
            m.isShowsIndoorMap = false
            m.showsUserLocation = false
            m.isShowTraffic = false
            serial += 1
            let initZoom = targetMpp > 0.75 ? Self.m04CachedZoomWide : Self.m04CachedZoomNarrow
            let job = M04Job(id: serial, frame: f, ax: ax.rounded(), ay: ay.rounded(),
                             bearing: bearing, targetMpp: targetMpp, centerForward: centerForward,
                             zoom: initZoom, flipped: false,
                             plainPixels: nil, au: side / 2, av: 307, mmX: Int((targetMpp * 1000).rounded()),
                             mmY: Int((targetMpp * 1000).rounded()), calibTries: 0, deadline: deadline)
            m04Pending = completion
            m04Job = job
            started = Date()
            timer?.invalidate()
            let budget = min(18.0, max(0.5, deadline?.timeIntervalSinceNow ?? 18.0))   // 0.16.2.233 硬截止收紧看门狗
            timer = Timer.scheduledTimer(withTimeInterval: budget, repeats: false) { [weak self] _ in
                guard let self = self, self.m04Job?.id == job.id else { return }
                self.finishM04(.failure(MapProcessingError.invalid("M04 双截图超时")))
            }
            applyM04Camera(job)
        } catch {
            m04Pending = nil; m04Job = nil
            completion(.failure(error))
        }
    }

    private func applyM04Camera(_ job: M04Job) {
        guard m04Job?.id == job.id, let m = map else { return }
        let rad = job.bearing * Double.pi / 180
        // 按样式前移相机中心（样式18: 55m，样式16/17 宽幅鸟瞰: 130m），保留充足前视余量
        let cx = job.ax + sin(rad) * job.centerForward
        let cy = job.ay + cos(rad) * job.centerForward
        m.isShowsBuildings = false
        m.centerCoordinate = CLLocationCoordinate2D(latitude: job.frame.lat(cy), longitude: job.frame.lng(cx))
        m.setZoomLevel(CGFloat(job.zoom), animated: false)
        m.cameraDegree = CGFloat(Self.m04Tilt)
        m.rotationDegree = Self.perspRotation(for: job.bearing)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in self?.calibrateM04(job) }
    }

    private func m04ScreenPt(_ job: M04Job, forward: Double, lateral: Double) -> CGPoint? {
        guard let m = map else { return nil }
        let rad = job.bearing * Double.pi / 180
        let north = forward * cos(rad) - lateral * sin(rad)
        let east = forward * sin(rad) + lateral * cos(rad)
        let coord = CLLocationCoordinate2D(latitude: job.frame.lat(job.ay + north), longitude: job.frame.lng(job.ax + east))
        return m.convert(coord, toPointTo: m)
    }

    private func calibrateM04(_ job: M04Job) {
        guard m04Job?.id == job.id, let m = map else { return }
        m.cameraDegree = CGFloat(Self.m04Tilt)
        m.rotationDegree = Self.perspRotation(for: job.bearing)
        guard let carPt = m04ScreenPt(job, forward: 0, lateral: 0),
              let ahead = m04ScreenPt(job, forward: 60, lateral: 0),
              let right = m04ScreenPt(job, forward: 0, lateral: 50),
              let left = m04ScreenPt(job, forward: 0, lateral: -50),
              let fwd = m04ScreenPt(job, forward: 25, lateral: 0),
              let back = m04ScreenPt(job, forward: -25, lateral: 0) else {
            finishM04(.failure(MapProcessingError.invalid("M04 投影不可用")))
            return
        }
        if !(ahead.y < carPt.y - 4 && right.x > carPt.x + 4) {
            if !job.flipped {
                Self.perspRotationSign = Self.perspRotationSign == 1 ? -1 : 1
                var flipped = job; flipped.flipped = true; m04Job = flipped
                m.rotationDegree = Self.perspRotation(for: job.bearing)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.calibrateM04(flipped) }
                return
            }
            finishM04(.failure(MapProcessingError.invalid("M04 朝向标定失败")))
            return
        }
        if Self.perspRotationSign == 0 { Self.perspRotationSign = -1 }

        let dxPx = max(1.0, hypot(Double(right.x - left.x), Double(right.y - left.y)))
        let dyPx = max(1.0, hypot(Double(fwd.x - back.x), Double(fwd.y - back.y)))
        let mmX = Int((100_000.0 / dxPx).rounded())
        let mmY = Int((50_000.0 / dyPx).rounded())
        let targetMm = job.targetMpp * 1000.0
        let err = Double(mmX) / targetMm
        if abs(err - 1.0) > 0.015 && job.calibTries < 3 {
            var adj = job
            let dz = log2(err)
            adj.zoom = max(15.5, min(18.5, job.zoom + dz))
            adj.calibTries += 1
            if job.targetMpp > 1.0 { Self.m04CachedZoomWide = adj.zoom } else { Self.m04CachedZoomNarrow = adj.zoom }
            m04Job = adj
            m.setZoomLevel(CGFloat(adj.zoom), animated: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.calibrateM04(adj) }
            return
        }
        // 防止高德相机未就绪时测出异常 mmX 导致画面突然放大/缩小
        let minMm = Int((targetMm * 0.80).rounded())
        let maxMm = Int((targetMm * 1.22).rounded())
        if mmX < minMm || mmX > maxMm {
            finishM04(.failure(MapProcessingError.invalid("M04 比例尺异常(\(mmX))，跳过本帧")))
            return
        }
        if job.targetMpp > 1.0 { Self.m04CachedZoomWide = job.zoom } else { Self.m04CachedZoomNarrow = job.zoom }
        var ready = job
        let side = Self.m04Side
        ready.au = max(16, min(side - 16, Int(carPt.x.rounded())))
        ready.av = max(16, min(side - 16, Int(carPt.y.rounded())))
        ready.mmX = max(100, min(5000, mmX))
        ready.mmY = max(100, min(5000, mmY))
        m04Job = ready
        shotM04(ready, buildings: false)
    }

    private static func decodeExact(_ cg: CGImage, width: Int, height: Int) -> [UInt32]? {
        guard width > 8, height > 8 else { return nil }
        var pixels = [UInt32](repeating: 0, count: width * height)
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? pixels : nil
    }

    private func shotM04(_ job: M04Job, buildings: Bool) {
        guard m04Job?.id == job.id, let m = map else { return }
        guard UIApplication.shared.applicationState == .active else { cancel(); return }
        m.takeSnapshot(in: m.bounds, timeoutInterval: 3) { [weak self] image, state in
            DispatchQueue.main.async {
                guard let self = self, var cur = self.m04Job, cur.id == job.id, self.m04Pending != nil else { return }
                if let dl = cur.deadline, Date() >= dl {
                    self.finishM04(.failure(MapProcessingError.invalid("M04 取图截止（移动中硬截止）")))
                    return
                }
                if Date().timeIntervalSince(self.started) > 14 {
                    self.finishM04(.failure(MapProcessingError.invalid("M04 画面未就绪")))
                    return
                }
                let side = Self.m04Side
                guard state == 1, let cg = image?.cgImage,
                      let pixels = Self.decodeExact(cg, width: side, height: side) else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.shotM04(job, buildings: buildings) }
                    return
                }
                // 确认下半区（车周区域）已真正渲染出不透明地图，避免 GPU 首拍空帧
                let startIdx = (side / 4) * side
                var opaque = 0, samples = 0
                var idx = startIdx
                while idx < pixels.count {
                    samples += 1
                    if (pixels[idx] >> 24) >= 200 { opaque += 1 }
                    idx += 131
                }
                if samples == 0 || opaque * 10 < samples * 8 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.shotM04(job, buildings: buildings) }
                    return
                }
                if !buildings {
                    cur.plainPixels = pixels
                    self.m04Job = cur
                    m.isShowsBuildings = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.shotM04(cur, buildings: true) }
                    return
                }
                guard let plain = cur.plainPixels else {
                    self.finishM04(.failure(MapProcessingError.invalid("M04 缺少无楼底图")))
                    return
                }
                self.finishM04(.success(M04Shot(
                    plain: plain, withBuildings: pixels,
                    width: side, height: side,
                    au: cur.au, av: cur.av, mmX: cur.mmX, mmY: cur.mmY,
                    bearing: cur.bearing, pitch: Self.m04Tilt, zoom: Double(m.zoomLevel)
                )))
            }
        }
    }

    private func finishM04(_ result: Result<M04Shot, Error>) {
        guard let done = m04Pending else { return }
        m04Pending = nil; m04Job = nil; serial += 1; timer?.invalidate(); timer = nil
        // 0.16.2.174：样式18 在前台连续出帧期间保持 MAMapView 热态（不归零 45° 倾角、不停渲染），
        // 避免每帧重新冷启动 GPU 导致 takeSnapshot 长时间重试/超时断帧；退后台或切出样式18 再停渲染。
        let t = Settings.shared.theme
        let keepWarm = (UIApplication.shared.applicationState == .active && (t == 16 || t == 17 || t == 18))
        if !keepWarm {
            if UIApplication.shared.applicationState == .active {
                map?.isShowsBuildings = false
                map?.cameraDegree = 0
                map?.rotationDegree = 0
            }
            map?.renderringDisabled = true; map?.isAllowDecreaseFrame = true
        } else {
            map?.isShowsBuildings = false
        }
        done(result)
    }
}

#if DEBUG
/// Explicit developer launch only; captures SDK output without changing navigation or saved settings.
private enum MapCaptureCheck {
    private static var started = false
    private static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("--map-capture-check") }
    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("map-capture-check")
    static func record(image: UIImage?, map: MAMapView, tile: Int, buildings: Bool) {
        guard enabled else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = tile == 1200 ? "base" : (buildings ? "buildings-on" : "buildings-off")
        let info: [String: Any] = ["zoom": map.zoomLevel, "camera": map.cameraDegree, "bounds": NSCoder.string(for: map.bounds), "frame": NSCoder.string(for: map.frame), "imageWidth": image?.cgImage?.width ?? 0, "imageHeight": image?.cgImage?.height ?? 0]
        if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: folder.appendingPathComponent(name + ".json"), options: .atomic) }
        if let png = image?.pngData() { try? png.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic) }
    }
    static func startIfRequested() {
        guard enabled, !started else { return }
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--map-capture-check"), args.count >= index + 6,
              let lat = Double(args[index+1]), let lng = Double(args[index+2]), let id = Int(args[index+3]),
              let cx = Double(args[index+4]), let cy = Double(args[index+5]) else { return }
        started = true
        try? FileManager.default.removeItem(at: folder)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            DispatchQueue.global(qos: .userInitiated).async {
                var messages = [String]()
                let result = Result { try AmapSdkRaster.build(MapGeo.Frame(refLat: lat, refLng: lng, id: id), cx: cx, cy: cy, includeBuildings: true, shouldCancel: { false }, onBuildingStatus: { messages.append($0) }).bytes }
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                switch result {
                case .success(let packet):
                    try? packet.write(to: folder.appendingPathComponent("map.bin"), options: .atomic)
                    messages.append("buildingFlag=\(RasterPacket.isBuilding(packet))")
                case .failure(let error): messages.append(error.localizedDescription)
                }
                try? messages.joined(separator: "\n").write(to: folder.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
            }
        }
    }
}
#endif

struct AmapCaptureSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.isUserInteractionEnabled = false; view.accessibilityElementsHidden = true
        AmapCaptureHost.shared.attach(view)
        GmsCaptureHost.shared.attach(view)
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
    static func dismantleUIView(_ uiView: UIView, coordinator: ()) {
        AmapCaptureHost.shared.detach(uiView)
        GmsCaptureHost.shared.detach(uiView)
    }
}
