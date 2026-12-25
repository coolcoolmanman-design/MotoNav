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
        var bestPixels: Int = -1        // 0.16.2.226：重试保留楼像素最多的一张 with，不接受最后一张更差的
        var earliestCapture = Date.distantPast   // 0.16.2.226：阶段最小沉降时刻，snapshotReady 不得提前
        var bldRetries: Int
        var stage: Stage
        var plainRetried = false        // 0.16.2.229：差分零楼时 plain 自愈重拍只做一次
        var buildingsOffAt = Date.distantPast  // 0.16.2.229：最近一次关楼时刻，plain 不得早于其后 1.0s
        var deadline: Date? = nil       // 0.16.2.233：移动中取图硬截止（nil = 预缓存/低速，沿用 15s 看门狗）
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
                    targetMpp: Double = 1.10, centerForward: Double = 150.0,   // 0.16.2.231：0.90/120→1.10/150，前向覆盖 386m→约 500m+，圆屏远景不再只有 2D 道路
                    deadline: Date? = nil,   // 0.16.2.233 移动中硬截止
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
                plainPixels: nil, withPixels: nil, bldRetries: 0, stage: .calibrating,
                deadline: deadline
            )
            pending = completion
            job = j
            started = Date()
            timer?.invalidate()
            // 0.16.2.233：硬截止时看门狗收紧到截止时刻（60km/h ≤6s），
            // 不再等满 15s 才放弃一帧注定出帧的图。
            let budget = min(15.0, max(0.5, deadline?.timeIntervalSinceNow ?? 15.0))
            timer = Timer.scheduledTimer(withTimeInterval: budget, repeats: false) { [weak self] _ in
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
        // 0.16.2.227 回退 .224 反转双拍到 .223 已实测顺序：关楼先拍 plain，再开楼拍 with。
        // 离线复现证明 plain 残留楼影 a>=0.95 时差分归零；先拍 with 再关楼无法保证 plain 干净。
        m.isBuildingsEnabled = false
        job?.buildingsOffAt = Date()   // 0.16.2.229：plain 最早时刻以关楼时刻为锚（≥关楼后 1.0s）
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
        if (ratio < 0.94 || ratio > 1.06) && cur.calibTries < 3 {   // 0.16.2.231：标定容差 ±22%→±6%（旧容差下传 0.90 实测 800mm/px 不纠偏，帧覆盖再缩水）
            let delta = Float(log2(ratio))
            cur.zoom = max(15.8, min(18.8, cur.zoom + delta))   // 0.16.2.231：下限 16.4→15.8，高纬度 1.10m/px 需 zoom<16.4，旧下限会卡住标定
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
        // 0.16.2.229：plain 最早 = max(标定后 0.45s, 关楼后 1.0s)。旧版关楼→约 0.61s 就拍 plain，
        // 上一帧 keepWarm 开楼的淡出未完 plain 带楼、差分归零且永不自愈（断点 1a）。
        cur.earliestCapture = max(Date().addingTimeInterval(0.45),
                                  cur.buildingsOffAt.addingTimeInterval(1.0))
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
        // 不早于本阶段最小沉降时刻（关楼后 plain 里的楼消失、开楼后挤出都要时间；
        // snapshotReady 只能顺延不能提前，否则 plain 残留楼影与 with 差分≈0）。
        // 0.16.2.229 防饿死：同 stage 顺延上限 floor+0.5s——snapshotReady 高频回调
        // 反复取消重排会把截图无限推后；已过 floor+0.5s 时立即拍（渲染守卫兜底重排）。
        let floor = job?.earliestCapture.timeIntervalSinceNow ?? 0
        let wait: TimeInterval
        if floor > 0 {
            wait = min(max(delay, floor), floor + 0.5)
        } else if floor < -0.5 {
            wait = 0
        } else {
            wait = delay
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
    }

    private func performCapture(jobId: Int) {
        guard var cur = job, cur.id == jobId, let m = map, pending != nil else { return }
        guard UIApplication.shared.applicationState == .active else { cancel(); return }
        if let dl = cur.deadline, Date() >= dl {
            finish(.failure(MapProcessingError.invalid("Google M04 取图截止（移动中硬截止）")))
            return
        }
        if Date().timeIntervalSince(started) > 13.5 {
            finish(.failure(MapProcessingError.invalid("Google M04 瓦片未就绪")))
            return
        }
        let side = Self.m04Side
        guard let pixels = snapshotPixels(of: m, width: side, height: side),
              Self.hasRenderedMap(pixels, side: side) else {
            // 0.16.2.229：重置沉降锚点再重排，避免防饿死上限让空帧重试零间隔自旋
            cur.earliestCapture = Date().addingTimeInterval(0.45)
            job = cur
            scheduleCapture(jobId: jobId, delay: 0.45)
            return
        }
        if cur.stage == .waitPlain {
            // .227/.228 plain 先拍（.223 已实测顺序）：关楼状态下 plain 保证无楼，
            // 再开楼等挤出拍 with；重试只重拍 with、plain 复用，不再关楼打掉远景。
            cur.plainPixels = pixels
            cur.stage = .waitBuildings
            cur.earliestCapture = Date().addingTimeInterval(0.65)
            job = cur
            m.isBuildingsEnabled = true
            scheduleCapture(jobId: jobId, delay: 0.65)
            return
        }
        guard cur.stage == .waitBuildings, let plain = cur.plainPixels else { return }
        let mask = MapfcEncoder.buildingMask(plain: plain, with: pixels, w: side, h: side, shading: .google, bearing: cur.bearing)
        let px = mask?.pixels ?? 0, top = mask?.topPixels ?? 0
        if px > cur.bestPixels { cur.bestPixels = px; cur.withPixels = pixels }
        let coverOK = px >= 3000 && top >= 400  // .235 验收600px太低，淡出未完成帧过关致建筑淡
        let goodEnough = px >= 1500 && cur.bldRetries >= 2
        // 0.16.2.233：硬截止剩余 ≤1s 不再重试——宁可楼少不要迟到，整帧放弃重取。
        if !coverOK && !goodEnough && cur.bldRetries < 3 && Date().timeIntervalSince(started) < 11.0
            && (cur.deadline.map { $0.timeIntervalSinceNow > 1.0 } ?? true) {
            cur.bldRetries += 1
            // 0.16.2.229 plain 自愈：差分零楼（best=0）先怀疑 plain 被上一帧楼影污染，
            // 关楼等 ≥1.0s 重拍 plain 再开楼拍 with（只做一次）；旧版重试只重拍 with、
            // plain 永不重拍，污染自持续永不自愈（断点 1a）。
            // plain 自愈要关楼等 1.0s + 开楼 0.65s，截止剩余 ≤2.5s 时跳过自愈直接重拍 with
            if cur.bestPixels <= 0 && !cur.plainRetried
                && (cur.deadline.map { $0.timeIntervalSinceNow > 2.5 } ?? true) {
                cur.plainRetried = true
                cur.stage = .waitPlain
                cur.plainPixels = nil
                cur.withPixels = nil
                cur.bestPixels = -1
                cur.buildingsOffAt = Date()
                cur.earliestCapture = Date().addingTimeInterval(1.0)
                job = cur
                m.isBuildingsEnabled = false
                scheduleCapture(jobId: jobId, delay: 1.0)
                return
            }
            cur.earliestCapture = Date().addingTimeInterval(0.50)
            job = cur
            scheduleCapture(jobId: jobId, delay: 0.50)
            return
        }
        job = cur
        // 0.16.2.229 零楼不算成功（断点 1b）：best <600px 返回 failure，
        // 触发 MapFeeder 同帧回退 Apple + Google 冷却，不再把零楼帧当成功下发。
        guard cur.bestPixels >= 600 else {
            finish(.failure(MapProcessingError.invalid("Google M04 无建筑 NO_BLD best=\(max(0, cur.bestPixels))px")))
            return
        }
        guard let plain = cur.plainPixels, let withB = cur.withPixels else { return }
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
        // 0.16.2.229：finish 一律关楼，取消 keepWarm 预热——保开楼会让下一帧 plain
        // 在楼淡出未完时拍到带楼底图、差分归零（断点 1a 自持续污染源头）。
        map?.isBuildingsEnabled = false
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
