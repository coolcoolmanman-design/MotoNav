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
    /// 0.16.2.206：对齐国内样式 16/17（18°~20° 微倾 + 0.90 m/px 宽幅 477m×477m），
    /// 消除 32°+0.65m/px 梯形收缩导致圆屏左右两侧露底无 3D 楼的问题。
    /// 0.16.2.223（C1）：海外单独 20°→24°，墙面投影面积约 +20% 强化 3D；
    /// au/av 与 mmX/mmY 均由 calibrate() 按 projection 实测投影点重算（非 20° 写死标定），
    /// 帧头 tilt 取 shot.pitch 随帧下发，故锚点/比例随倾角自适应；24° 梯形收缩远小于
    /// .206 记录的 32° 露底情形，但圆屏左右上边缘覆盖仍需实机验证（见 .223 发布稿）。
    // 0.16.2.224：24°→20°。实测 24° 上半屏道路放射状拉伸：手机倾斜截图被固件当线性纹理
    // 再做一次透视 warp，双重透视在远端非均匀放大；回落到与国内（18°）接近的 20°
    // 同时减轻拉伸与梯形收缩（横向覆盖变宽），墙面投影靠倒角补墙/方向光照补偿。
    static let m04Tilt: Double = 20.0
    private static var cachedZoom: Float = 17.2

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
        var withPixels: [UInt32]?
        var bldRetries: Int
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

    /// 0.16.2.205：只隐藏文字/POI/公交站牌，绝不修改 landscape / landscape.man_made 样式！
    /// Google Maps iOS SDK 9.x 一旦给 landscape.man_made 设自定义 color/visibility 会压平/禁用 3D 建筑挤出，
    /// 保持默认地形样式 + 仅关标签即可 100% 保留 App 截图同款原生 3D 建筑，同时画面零杂字。
    private static let cleanLabelsOffStyleJSON = """
    [
      {"elementType":"labels","stylers":[{"visibility":"off"}]},
      {"featureType":"poi","stylers":[{"visibility":"off"}]},
      {"featureType":"transit","stylers":[{"visibility":"off"}]}
    ]
    """

    private lazy var cleanStyle: GMSMapStyle? = try? GMSMapStyle(jsonString: Self.cleanLabelsOffStyleJSON)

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
            m.isIndoorEnabled = false
            m.isTrafficEnabled = false
            m.isMyLocationEnabled = false
            m.settings.compassButton = false
            m.settings.myLocationButton = false
            m.settings.setAllGesturesEnabled(false)
            m.isUserInteractionEnabled = false
            m.isAccessibilityElement = false
            m.accessibilityElementsHidden = true
            m.mapStyle = cleanStyle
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
                    targetMpp: Double = 0.90, centerForward: Double = 120.0,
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
                plainPixels: nil, withPixels: nil, bldRetries: 0, stage: .calibrating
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
        // 0.16.2.224：反转双拍顺序——保持开楼热态先拍 withBuildings（远景挤出在上一帧后
        // 一直加载，不再每帧关楼重挤、远景没等到就拍走），再关楼拍 plain，拍完立即重新开楼预热。
        m.isBuildingsEnabled = true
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
        cur.stage = .waitBuildings
        job = cur
        scheduleCapture(jobId: cur.id, delay: 0.35)
    }

    // MARK: - GMSMapViewDelegate

    func mapViewSnapshotReady(_ mapView: GMSMapView) {
        guard let cur = job else { return }
        if cur.stage == .waitBuildings {
            scheduleCapture(jobId: cur.id, delay: 0.18)
        } else if cur.stage == .waitPlain {
            scheduleCapture(jobId: cur.id, delay: 0.12)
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
        if cur.stage == .waitBuildings {
            // 覆盖率验收（0.16.2.224）：旧版只查「有任意一栋楼」，近景先到就整帧接受，
            // 系统性拍到下半有楼、上半没楼。现在要求总楼像素与上带（远景）像素达标，
            // 不达标每 0.35s 重拍 withBuildings（楼保持开着持续挤出），最多 3 次。
            // plain 未拍时用「与上一帧 with 图差分」不可行，改用亮度纹理近似不可靠，
            // 故先存 with 图、拍 plain 后在 waitPlain 阶段做真掩膜验收，不达标整轮重来。
            cur.withPixels = pixels
            cur.stage = .waitPlain
            job = cur
            m.isBuildingsEnabled = false
            scheduleCapture(jobId: jobId, delay: 0.30)
            return
        }
        guard cur.stage == .waitPlain, let withB = cur.withPixels else { return }
        let plain = pixels
        let checkMask = MapfcEncoder.buildingMask(plain: plain, with: withB, w: side, h: side, shading: .google, bearing: cur.bearing)
        let coverOK = (checkMask?.pixels ?? 0) >= 600 && (checkMask?.topPixels ?? 0) >= 60
        if !coverOK && cur.bldRetries < 3 && Date().timeIntervalSince(started) < 11.0 {
            cur.bldRetries += 1
            cur.stage = .waitBuildings
            job = cur
            m.isBuildingsEnabled = true
            scheduleCapture(jobId: jobId, delay: 0.45)
            return
        }
        m.isBuildingsEnabled = true   // 立即重新开楼，为下一帧远景挤出预热
        let shot = AmapCaptureHost.M04Shot(
            plain: plain, withBuildings: withB,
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

    /// Google 标准浅色无标签底图 4 类语义分类（水系 #aadaff / 绿地 #ceead6 / 道路白+黄橙主干道 / 浅灰地面）
    static func classifyGoogleSemanticBase(_ pixels: [UInt32], w: Int, h: Int) -> [UInt8] {
        var out = [UInt8](repeating: MapGeo.PX_BLOCK, count: w * h)
        for i in 0..<(w * h) {
            let p = pixels[i]
            let r = Int((p >> 16) & 255), g = Int((p >> 8) & 255), b = Int(p & 255)
            if b >= 175 && b - r >= 22 && b >= g {
                out[i] = MapGeo.PX_WATER
            } else if g >= 175 && g - r >= 10 && g - b >= 8 {
                out[i] = MapGeo.PX_PARK
            } else if (r >= 248 && g >= 248 && b >= 248)
                || (r >= 235 && g >= 180 && r - b >= 35) {
                out[i] = MapGeo.PX_ROAD
            } else {
                out[i] = MapGeo.PX_BLOCK
            }
        }
        return out
    }
}
