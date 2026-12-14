import UIKit
import CoreLocation
import GoogleMaps

/// 0.16.2.203：海外 M04 3D 离屏 Google Maps SDK（GMSMapView）双截图宿主。
/// - 与国内 AmapCaptureHost 同构：挂在主窗口最底层复用单个 530×530pt GMSMapView 实例（移动镜头不重复建图，省配额）；
/// - 注入纯净语义 GMSMapStyle（100% 关掉文字/POI/地铁站牌，并锁定灰地/白路/绿地/蓝水纯色），底图零误判白块；
/// - 同相机位置先 isBuildingsEnabled=false 截 plain，再 isBuildingsEnabled=true 截 withBuildings，
///   精准抠出 Google 原生 3D 建筑屋顶 + 受光/背光立体侧墙，交给 MapfcEncoder.encodeM04 下发圆屏。
final class GmsCaptureHost: NSObject, GMSMapViewDelegate {
    static let shared = GmsCaptureHost()

    static let m04Side = AmapCaptureHost.m04Side          // 530
    static let m04Tilt: Double = 32.0                     // 32° 立体视角：清晰拉出 Google 3D 屋顶与三面侧墙层次
    private static var cachedZoom: Float = 17.7

    private struct Job {
        let id: Int
        let frame: MapGeo.Frame
        let ax: Double
        let ay: Double
        let bearing: Double
        let targetMpp: Double
        let centerForward: Double
        var zoom: Float
        var calibTries: Int
        var au: Int
        var av: Int
        var mmX: Int
        var mmY: Int
        var plainPixels: [UInt32]?
        var stage: Stage
    }

    private enum Stage {
        case calibrating
        case waitPlain
        case waitBuildings
    }

    private weak var container: UIView?
    private var map: GMSMapView?
    private var serial = 0
    private var job: Job?
    private var pending: ((Result<AmapCaptureHost.M04Shot, Error>) -> Void)?
    private var started = Date.distantPast
    private var timer: Timer?
    private var settleWork: DispatchWorkItem?
    private var observer: NSObjectProtocol?

    /// 无楼底图样式：彻底隐藏 landscape.man_made（否则 Google 在 isBuildingsEnabled=false 时仍画 2D 建筑投影，
    /// 导致 plain 与 withBuildings 屋顶重叠区差分为 0，只剩空心细线轮廓）。
    private static let plainStyleJSON = """
    [
      {"elementType":"labels","stylers":[{"visibility":"off"}]},
      {"featureType":"poi","stylers":[{"visibility":"off"}]},
      {"featureType":"transit","stylers":[{"visibility":"off"}]},
      {"featureType":"landscape","elementType":"geometry","stylers":[{"color":"#d4d8dc"}]},
      {"featureType":"landscape.man_made","stylers":[{"visibility":"off"}]},
      {"featureType":"landscape.natural","elementType":"geometry","stylers":[{"color":"#98dc90"}]},
      {"featureType":"poi.park","elementType":"geometry","stylers":[{"visibility":"on"},{"color":"#88d888"}]},
      {"featureType":"water","elementType":"geometry","stylers":[{"color":"#5cb4f2"}]},
      {"featureType":"road","elementType":"geometry.fill","stylers":[{"color":"#ffffff"}]},
      {"featureType":"road","elementType":"geometry.stroke","stylers":[{"color":"#dce0e4"}]}
    ]
    """

    /// 开楼 3D 样式：恢复 landscape.man_made 为高亮暖象牙白（#faf6ea，与 #d4d8dc 地面差值 > 34 RGB），
    /// 配合 isBuildingsEnabled=true 的原生立体阴影侧墙，一次差分 100% 实心抠出屋顶 + 受光墙 + 背光墙。
    private static let buildingsStyleJSON = """
    [
      {"elementType":"labels","stylers":[{"visibility":"off"}]},
      {"featureType":"poi","stylers":[{"visibility":"off"}]},
      {"featureType":"transit","stylers":[{"visibility":"off"}]},
      {"featureType":"landscape","elementType":"geometry","stylers":[{"color":"#d4d8dc"}]},
      {"featureType":"landscape.man_made","elementType":"geometry","stylers":[{"visibility":"on"},{"color":"#faf6ea"}]},
      {"featureType":"landscape.natural","elementType":"geometry","stylers":[{"color":"#98dc90"}]},
      {"featureType":"poi.park","elementType":"geometry","stylers":[{"visibility":"on"},{"color":"#88d888"}]},
      {"featureType":"water","elementType":"geometry","stylers":[{"color":"#5cb4f2"}]},
      {"featureType":"road","elementType":"geometry.fill","stylers":[{"color":"#ffffff"}]},
      {"featureType":"road","elementType":"geometry.stroke","stylers":[{"color":"#dce0e4"}]}
    ]
    """

    private lazy var plainStyle: GMSMapStyle? = try? GMSMapStyle(jsonString: Self.plainStyleJSON)
    private lazy var buildingsStyle: GMSMapStyle? = try? GMSMapStyle(jsonString: Self.buildingsStyleJSON)

    func attach(_ view: UIView) {
        container = view
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil, queue: .main
            ) { [weak self] _ in self?.cancel() }
        }
    }

    func detach(_ view: UIView) {
        if container === view {
            cancel()
            map?.removeFromSuperview()
            map = nil
            container = nil
        }
    }

    func cancel() {
        settleWork?.cancel(); settleWork = nil
        timer?.invalidate(); timer = nil
        if let done = pending {
            pending = nil; job = nil; serial += 1
            done(.failure(MapProcessingError.cancelled))
        } else {
            job = nil; serial += 1
        }
    }

    private func ensureMap(size: CGFloat) throws -> GMSMapView {
        guard UIApplication.shared.applicationState == .active, let view = container, view.window != nil else {
            throw MapProcessingError.invalid("Google 3D 截图需保持 App 在前台")
        }
        let key = Settings.shared.googleKeyInUse
        guard !key.isEmpty else {
            throw MapProcessingError.invalid("未填写 Google Maps API Key")
        }
        if !OverseasMotorMap.apiKeyRegistered {
            GMSServices.provideAPIKey(key)
            OverseasMotorMap.apiKeyRegistered = true
        }
        let m: GMSMapView
        if let existing = map {
            m = existing
        } else {
            m = GMSMapView(frame: CGRect(x: 0, y: 0, width: size, height: size))
            m.contentScaleFactor = 1.0
            m.layer.contentsScale = 1.0
            m.mapType = .normal
            m.isBuildingsEnabled = false
        m.mapStyle = plainStyle
            m.isIndoorEnabled = false
            m.isTrafficEnabled = false
            m.isMyLocationEnabled = false
            m.settings.compassButton = false
            m.settings.myLocationButton = false
            m.settings.setAllGesturesEnabled(false)
            m.isUserInteractionEnabled = false
            m.isAccessibilityElement = false
            m.accessibilityElementsHidden = true
            m.mapStyle = plainStyle
            m.delegate = self
            view.addSubview(m)
            map = m
        }
        m.transform = .identity
        m.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        m.center = CGPoint(x: size / 2, y: size / 2)
        m.layoutIfNeeded()
        return m
    }

    func captureM04(frame f: MapGeo.Frame, ax: Double, ay: Double, bearing: Double,
                    targetMpp: Double = 0.75, centerForward: Double = 80.0,
                    completion: @escaping (Result<AmapCaptureHost.M04Shot, Error>) -> Void) {
        precondition(Thread.isMainThread)
        guard pending == nil else {
            completion(.failure(MapProcessingError.invalid("Google 正在取上一帧 M04 底图")))
            return
        }
        do {
            let side = Self.m04Side
            let m = try ensureMap(size: CGFloat(side))
            serial += 1
            let j = Job(
                id: serial, frame: f, ax: ax.rounded(), ay: ay.rounded(),
                bearing: bearing, targetMpp: targetMpp, centerForward: centerForward,
                zoom: Self.cachedZoom, calibTries: 0,
                au: side / 2, av: 307,
                mmX: Int((targetMpp * 1000).rounded()), mmY: Int((targetMpp * 1000).rounded()),
                plainPixels: nil, stage: .calibrating
            )
            pending = completion
            job = j
            started = Date()
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
                guard let self, self.job?.id == j.id else { return }
                self.finish(.failure(MapProcessingError.invalid("Google M04 3D 截图超时")))
            }
            applyCamera(j, on: m)
        } catch {
            pending = nil; job = nil
            completion(.failure(error))
        }
    }

    private func applyCamera(_ j: Job, on m: GMSMapView) {
        let rad = j.bearing * Double.pi / 180.0
        let cx = j.ax + sin(rad) * j.centerForward
        let cy = j.ay + cos(rad) * j.centerForward
        let center = CLLocationCoordinate2D(latitude: j.frame.lat(cy), longitude: j.frame.lng(cx))
        m.isBuildingsEnabled = false
        m.mapStyle = plainStyle
        let cam = GMSCameraPosition(
            target: center,
            zoom: j.zoom,
            bearing: j.bearing,
            viewingAngle: Self.m04Tilt
        )
        m.camera = cam
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            self?.calibrate(jobId: j.id)
        }
    }

    private func screenPt(_ j: Job, on m: GMSMapView, forward: Double, lateral: Double) -> CGPoint {
        let rad = j.bearing * Double.pi / 180.0
        let north = forward * cos(rad) - lateral * sin(rad)
        let east = forward * sin(rad) + lateral * cos(rad)
        let coord = CLLocationCoordinate2D(latitude: j.frame.lat(j.ay + north), longitude: j.frame.lng(j.ax + east))
        return m.projection.point(for: coord)
    }

    private func calibrate(jobId: Int) {
        guard var cur = job, cur.id == jobId, let m = map else { return }
        let carPt = screenPt(cur, on: m, forward: 0, lateral: 0)
        let rightPt = screenPt(cur, on: m, forward: 0, lateral: 50)
        let leftPt = screenPt(cur, on: m, forward: 0, lateral: -50)
        let fwdPt = screenPt(cur, on: m, forward: 25, lateral: 0)
        let backPt = screenPt(cur, on: m, forward: -25, lateral: 0)
        let dxPx = max(1.0, hypot(Double(rightPt.x - leftPt.x), Double(rightPt.y - leftPt.y)))
        let dyPx = max(1.0, hypot(Double(fwdPt.x - backPt.x), Double(fwdPt.y - backPt.y)))
        let mmX = Int((100_000.0 / dxPx).rounded())
        let mmY = Int((50_000.0 / dyPx).rounded())
        let targetMm = cur.targetMpp * 1000.0
        let ratio = Double(mmX) / max(100.0, targetMm)
        if (ratio < 0.78 || ratio > 1.28) && cur.calibTries < 2 {
            let delta = Float(log2(ratio))
            cur.zoom = max(16.4, min(18.8, cur.zoom + delta))
            cur.calibTries += 1
            job = cur
            applyCamera(cur, on: m)
            return
        }
        Self.cachedZoom = cur.zoom
        let side = Self.m04Side
        cur.au = max(16, min(side - 16, Int(carPt.x.rounded())))
        cur.av = max(16, min(side - 16, Int(carPt.y.rounded())))
        cur.mmX = max(250, min(4000, mmX))
        cur.mmY = max(250, min(4000, mmY))
        cur.stage = .waitPlain
        job = cur
        scheduleCapture(jobId: cur.id, delay: 0.45)
    }

    // MARK: - GMSMapViewDelegate

    func mapViewSnapshotReady(_ mapView: GMSMapView) {
        guard let cur = job else { return }
        if cur.stage == .waitPlain {
            scheduleCapture(jobId: cur.id, delay: 0.12)
        } else if cur.stage == .waitBuildings {
            scheduleCapture(jobId: cur.id, delay: 0.18)
        }
    }

    private func scheduleCapture(jobId: Int, delay: TimeInterval) {
        settleWork?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.performCapture(jobId: jobId)
        }
        settleWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func performCapture(jobId: Int) {
        guard var cur = job, cur.id == jobId, let m = map, pending != nil else { return }
        guard UIApplication.shared.applicationState == .active else { cancel(); return }
        if Date().timeIntervalSince(started) > 13.5 {
            finish(.failure(MapProcessingError.invalid("Google M04 瓦片未就绪")))
            return
        }
        let side = Self.m04Side
        guard let pixels = snapshotPixels(of: m, width: side, height: side),
              Self.hasRenderedMap(pixels, side: side) else {
            scheduleCapture(jobId: jobId, delay: 0.45)
            return
        }
        if cur.stage == .waitPlain {
            cur.plainPixels = pixels
            cur.stage = .waitBuildings
            job = cur
            m.mapStyle = buildingsStyle
            m.isBuildingsEnabled = true
            scheduleCapture(jobId: jobId, delay: 0.45)
            return
        }
        guard cur.stage == .waitBuildings, let plain = cur.plainPixels else { return }
        let shot = AmapCaptureHost.M04Shot(
            plain: plain, withBuildings: pixels,
            width: side, height: side,
            au: cur.au, av: cur.av, mmX: cur.mmX, mmY: cur.mmY,
            bearing: cur.bearing, pitch: Self.m04Tilt, zoom: Double(cur.zoom)
        )
        finish(.success(shot))
    }

    private func snapshotPixels(of m: GMSMapView, width: Int, height: Int) -> [UInt32]? {
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1.0
        fmt.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: CGRect(x: 0, y: 0, width: width, height: height), format: fmt)
        let img = renderer.image { _ in
            m.drawHierarchy(in: CGRect(x: 0, y: 0, width: width, height: height), afterScreenUpdates: true)
        }
        guard let cg = img.cgImage else { return nil }
        var pixels = [UInt32](repeating: 0, count: width * height)
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? pixels : nil
    }

    /// 确认 Metal 图层已渲染出有效地图画面（非全黑/全白/单一纯色空帧）
    private static func hasRenderedMap(_ pixels: [UInt32], side: Int) -> Bool {
        guard pixels.count == side * side else { return false }
        let start = (side / 4) * side
        var minLum = 255, maxLum = 0, nonBlack = 0, samples = 0
        var i = start
        while i < pixels.count {
            let p = pixels[i]
            let r = Int((p >> 16) & 255), g = Int((p >> 8) & 255), b = Int(p & 255)
            let l = (r * 299 + g * 587 + b * 114) / 1000
            if l > 20 { nonBlack += 1 }
            if l < minLum { minLum = l }
            if l > maxLum { maxLum = l }
            samples += 1
            i += 131
        }
        return samples > 0 && nonBlack * 10 >= samples * 8 && (maxLum - minLum) >= 8
    }

    private func finish(_ result: Result<AmapCaptureHost.M04Shot, Error>) {
        settleWork?.cancel(); settleWork = nil
        timer?.invalidate(); timer = nil
        guard let done = pending else { return }
        pending = nil; job = nil; serial += 1
        let t = Settings.shared.theme
        let keepWarm = (UIApplication.shared.applicationState == .active
                        && Settings.shared.overseasNav
                        && (t == 16 || t == 17 || t == 18))
        if !keepWarm {
            map?.isBuildingsEnabled = false
        }
        done(result)
    }

    /// Google 纯净语义样式（#e0e0e0 灰地 / #ffffff 白路 / #90dc90 绿地 / #68b8f4 蓝水）4 类极速精准分类
    static func classifyGoogleSemanticBase(_ pixels: [UInt32], w: Int, h: Int) -> [UInt8] {
        var out = [UInt8](repeating: MapGeo.PX_BLOCK, count: w * h)
        for i in 0..<(w * h) {
            let p = pixels[i]
            let r = Int((p >> 16) & 255), g = Int((p >> 8) & 255), b = Int(p & 255)
            if b >= 170 && b - r >= 30 && b >= g {
                out[i] = MapGeo.PX_WATER
            } else if g >= 170 && g - r >= 22 && g - b >= 22 {
                out[i] = MapGeo.PX_PARK
            } else if r >= 244 && g >= 244 && b >= 244 {
                out[i] = MapGeo.PX_ROAD
            } else {
                out[i] = MapGeo.PX_BLOCK
            }
        }
        return out
    }
}
