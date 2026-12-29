import Foundation
import SwiftUI
import CoreLocation
import CoreMotion
import HealthKit
import WatchConnectivity

// MARK: - 心率区间定义（Z1-Z5，与圆屏 & Watch 保持 100% 一致）

enum CyclingHRZone: Int, CaseIterable {
    case z1 = 1, z2 = 2, z3 = 3, z4 = 4, z5 = 5

    var shortName: String { "Z\(rawValue)" }

    var label: String {
        switch self {
        case .z1: return "恢复"
        case .z2: return "燃脂"
        case .z3: return "有氧"
        case .z4: return "阈值"
        case .z5: return "极限"
        }
    }

    var color: Color {
        switch self {
        case .z1: return Color(red: 0.56, green: 0.59, blue: 0.65)
        case .z2: return Color(red: 0.22, green: 0.74, blue: 0.97)
        case .z3: return Color(red: 0.19, green: 0.85, blue: 0.45)
        case .z4: return Color(red: 1.00, green: 0.62, blue: 0.11)
        case .z5: return Color(red: 1.00, green: 0.23, blue: 0.42)
        }
    }

    static func from(hr: Int, maxHr: Int) -> CyclingHRZone {
        guard hr > 0, maxHr > 80 else { return .z1 }
        let ratio = Double(hr) / Double(maxHr)
        if ratio < 0.60 { return .z1 }
        if ratio < 0.70 { return .z2 }
        if ratio < 0.80 { return .z3 }
        if ratio < 0.90 { return .z4 }
        return .z5
    }
}

// MARK: - 个人骑行参数配置（持久化）

struct CyclingProfile: Codable, Equatable {
    var age: Int = 32
    var customMaxHr: Int = 0        // 0 = 自动按 220 - age
    var restingHr: Int = 60
    var riderKg: Double = 70.0
    var bikeKg: Double = 9.5
    var autoPauseEnabled: Bool = true
    var autoPauseKmh: Double = 2.5
    var weeklyGoalKm: Double = 100.0

    var effectiveMaxHr: Int {
        customMaxHr >= 120 ? customMaxHr : max(140, min(210, 220 - age))
    }

    var totalMassKg: Double { max(40.0, riderKg + bikeKg) }

    static func load() -> CyclingProfile {
        guard let data = UserDefaults.standard.data(forKey: "cycling_profile_v1"),
              let p = try? JSONDecoder().decode(CyclingProfile.self, from: data) else {
            return CyclingProfile()
        }
        return p
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: "cycling_profile_v1")
        }
    }
}

// MARK: - 实时骑行核心会话引擎（GPS + 气压计 + Watch 心率 + 圆屏联动 + 手动写 Apple 健身）

final class CyclingSession: NSObject, ObservableObject {
    static let shared = CyclingSession()

    enum Mode: Int {
        case idle = 0
        case free = 1       // 自由骑行码表（圆屏默认主码表盘）
        case route = 2      // 路线骑行模式（圆屏默认骑行小地图）
    }

    // 状态与导航呈现
    @Published var mode: Mode = .idle
    @Published var showLiveScreen = false
    @Published private(set) var isSimulated = false
    @Published var pendingFinishRide: RideRecorder.Ride? = nil
    @Published var profile: CyclingProfile = CyclingProfile.load() {
        didSet { profile.save() }
    }

    // 实时遥测数据
    @Published private(set) var isPaused = false
    @Published private(set) var autoPaused = false
    @Published private(set) var manualPaused = false
    @Published private(set) var speedKmh: Double = 0
    @Published private(set) var avgSpeedKmh: Double = 0
    @Published private(set) var maxSpeedKmh: Double = 0
    @Published private(set) var distanceM: Double = 0
    @Published private(set) var movingSec: Double = 0
    @Published private(set) var elapsedSec: Double = 0
    @Published private(set) var elevationM: Double = 0
    @Published private(set) var gradePct: Double = 0
    @Published private(set) var ascentM: Double = 0
    @Published private(set) var descentM: Double = 0
    @Published private(set) var estimatedPowerW: Int = 0
    @Published private(set) var kcal: Double = 0

    // 心率与全量体能传感器（Apple Watch 实时回传：心率 / 动态热量 / 踏频 / 实测功率 / 距离速度）
    @Published private(set) var liveHr: Int = 0
    @Published private(set) var avgHr: Int = 0
    @Published private(set) var maxHr: Int = 0
    @Published private(set) var hrZone: CyclingHRZone = .z1
    @Published private(set) var zoneSeconds: [Int] = [0, 0, 0, 0, 0]
    @Published private(set) var watchHrFresh = false
    @Published private(set) var watchStatusText = "未连接"
    @Published private(set) var liveCadence: Int = 0
    @Published private(set) var watchPowerW: Int = 0
    @Published private(set) var watchKcal: Double = 0
    @Published private(set) var watchDistM: Double = 0
    @Published private(set) var watchSpeedKmh: Double = 0

    var displayPowerW: Int { watchPowerW > 0 ? watchPowerW : estimatedPowerW }
    var hasRealPower: Bool { watchPowerW > 0 }

    // 圈数与实时曲线缓冲
    @Published private(set) var laps: [RideRecorder.LapSummary] = []
    @Published private(set) var lapToastText: String? = nil
    @Published private(set) var liveFixes: [RideRecorder.Fix] = []
    @Published private(set) var liveRouteCoordinate: CLLocationCoordinate2D? = nil
    @Published private(set) var headingDegrees: Double = 0
    @Published private(set) var barometerAvailable = CMAltimeter.isRelativeAltitudeAvailable()
    @Published private(set) var gpsAccuracyM: Double = -1
    @Published private(set) var currentRoundPage: Int = 0    // 0=主码表盘, 1=曲线页, 2=小地图

    /// 当前路线骑行的完整规划路线坐标：
    /// 国内 Apple MKMapView（高德底图）叠线与标注直接使用 GCJ-02（高德路线点本身已是 GCJ-02，不可再转 WGS-84，否则偏移 ~450m 穿楼）；
    /// 海外路线本身为 WGS-84，同样直接透传。
    var activePlannedRouteCoords: [CLLocationCoordinate2D] {
        guard mode == .route || WebMotorSession.shared.fitnessCyclingActive,
              let route = WebMotorSession.shared.route, route.points.count >= 2 else { return [] }
        return route.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) }
    }

    var isActive: Bool { mode != .idle }
    var currentLapNumber: Int { laps.count + 1 }

    // 内部传感器与状态
    private let locMgr = CLLocationManager()
    private let altimeter = CMAltimeter()
    private let healthStore = HKHealthStore()
    private var tickTimer: Timer?
    private var startedAt = Date()
    private var lastTickAt = Date()
    private var lastFixLoc: CLLocation?
    private var lowSpeedSince: Date?

    // 气压计融合状态
    private var baseAltM: Double?
    private var lastBaroRelM: Double?
    private var lastAscentRefM: Double?
    private var gradeWindow: [(distM: Double, altM: Double)] = []
    private var smoothedPower: Double = 0

    // 心率统计与 Watch 保鲜
    private var hrSampleSum: Int = 0
    private var hrSampleCount: Int = 0
    private var lastWatchHrAt: Date?
    private var lastReliableHlt: String = ""
    private var powerSum: Int = 0
    private var powerSamples: Int = 0

    // 当前圈基准
    private var lapStartTime = Date()
    private var lapStartMeters: Double = 0
    private var lapStartAscent: Double = 0
    private var lapHrSum: Int = 0
    private var lapHrCount: Int = 0
    private var lapMovingSec: Double = 0
    private var lapToastWork: DispatchWorkItem?
    private var bleSynced = false
    private var tickCount = 0
    private var sessionToken = UUID()

    private override init() {
        super.init()
        locMgr.delegate = self
        locMgr.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locMgr.distanceFilter = 2
        locMgr.activityType = .fitness
        locMgr.pausesLocationUpdatesAutomatically = false
    }

    // MARK: - 生命周期控制

    func start(mode newMode: Mode = .free, simulated: Bool = false, presentLiveScreen: Bool = true) {
        if isActive {
            if presentLiveScreen { showLiveScreen = true }
            return
        }
        resetState()
        mode = newMode
        isSimulated = simulated
        // 0.16.2.243：无论自由骑行还是路线骑行，默认先进入主码表盘（页 0），
        // 路线骑行顶栏自带转向简标，右滑/左滑丝滑切换曲线页与骑行小地图。
        currentRoundPage = 0
        startedAt = Date()
        lastTickAt = startedAt
        lapStartTime = startedAt
        showLiveScreen = presentLiveScreen
        bleSynced = false
        liveRouteCoordinate = nil
        headingDegrees = 0
        tickCount = 0
        let tok = UUID()
        sessionToken = tok

        WatchNavBridge.shared.refreshStatus()

        if !simulated {
            // 启动独立高精度定位 + 后台保活
            if locMgr.authorizationStatus == .notDetermined {
                locMgr.requestAlwaysAuthorization()
            }
            if Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") != nil {
                locMgr.allowsBackgroundLocationUpdates = true
            }
            locMgr.startUpdatingLocation()

            // 启动 iPhone 气压计相对海拔追踪
            if CMAltimeter.isRelativeAltitudeAvailable() {
                barometerAvailable = true
                altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
                    guard let self, let data, self.isActive else { return }
                    self.handleBarometer(relMeters: data.relativeAltitude.doubleValue)
                }
            }
        }

        // 尝试自动拉起 Apple Watch 骑行体能训练（若已授 HealthKit 权限）
        wakeWatchCyclingWorkout()

        // 1Hz 主心跳：推进计时、推送圆屏 #CYC/#HLT、同步 Watch 与灵动岛
        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.onTick1Hz()
        }
        pushToRoundScreen(forcePage: currentRoundPage, reliable: true)
        pushToWatch(force: true)

        // 0.16.2.243：启动后 0.6s / 1.6s 各做一次可靠补发，确保与路线初始化 "C"/地图包并发时圆屏必进骑行态
        for delay in [0.6, 1.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isActive, self.sessionToken == tok else { return }
                self.pushToRoundScreen(forcePage: self.currentRoundPage, reliable: true)
                self.pushToWatch(force: true)
            }
        }
    }

    /// 0.16.2.246：路线骑行（含模拟路线骑行）同步速度/里程/暂停、地图显示坐标（国内保持 GCJ-02 零偏移）与第一人称航向角；
    /// `liveFixes` 仍保持标准 WGS-84（供 GPX 1.1 导出），地图绘制时再按国内底图统一转换 GCJ-02。
    func ingestRouteTelemetry(speedKmh newSpeed: Double, progressM: Double, paused: Bool, simulated: Bool, lat: Double = 0, lng: Double = 0, heading: Double? = nil) {
        guard isActive, mode == .route else { return }
        if let h = heading, h.isFinite {
            headingDegrees = ((h.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
        }
        let hasValidCoord = lat.isFinite && lng.isFinite && (abs(lat) > 0.001 || abs(lng) > 0.001)
        if hasValidCoord {
            // 国内路线点本身已是 GCJ-02，海外已是 WGS-84，直接给 MKMapView 作为骑手位置实现 0 偏移贴路
            liveRouteCoordinate = CLLocationCoordinate2D(latitude: lat, longitude: lng)
            if simulated && !paused {
                let wgs: (lat: Double, lng: Double) = Settings.shared.overseasNav
                    ? (lat, lng)
                    : MapGeo.gcjToWgs(lat, lng)
                let shouldAppend: Bool
                if let last = liveFixes.last {
                    let d = CLLocation(latitude: last.lat, longitude: last.lng)
                        .distance(from: CLLocation(latitude: wgs.lat, longitude: wgs.lng))
                    shouldAppend = d >= 4.0
                } else {
                    shouldAppend = true
                }
                if shouldAppend {
                    liveFixes.append(RideRecorder.Fix(
                        lat: wgs.lat,
                        lng: wgs.lng,
                        time: Date(),
                        speed: max(0, newSpeed / 3.6),
                        ele: elevationM,
                        grade: gradePct,
                        hr: watchHrFresh && liveHr > 0 ? liveHr : nil,
                        cadence: liveCadence > 0 ? liveCadence : nil,
                        power: displayPowerW > 0 ? displayPowerW : nil,
                        lap: currentLapNumber
                    ))
                }
            }
        }
        if simulated {
            manualPaused = paused
            autoPaused = false
            syncPauseFlag()
            speedKmh = paused ? 0 : max(0, newSpeed)
            if !paused && speedKmh > maxSpeedKmh { maxSpeedKmh = speedKmh }
            if progressM > distanceM { distanceM = progressM }
        }
    }

    func toggleManualPause() {
        guard isActive else { return }
        manualPaused.toggle()
        if !manualPaused {
            autoPaused = false
            lowSpeedSince = nil
        }
        syncPauseFlag()
        pushToRoundScreen()
        pushToWatch(force: true)
    }

    func recordLap() {
        guard isActive else { return }
        let lapDist = max(0, distanceM - lapStartMeters)
        let lapAsc = max(0, ascentM - lapStartAscent)
        let lapDur = max(1, lapMovingSec)
        let lapAvgKmh = (lapDist / lapDur) * 3.6
        let lapAvgHr = lapHrCount > 0 ? Int((Double(lapHrSum) / Double(lapHrCount)).rounded()) : liveHr
        let summary = RideRecorder.LapSummary(
            index: laps.count + 1,
            started: lapStartTime,
            durationSec: lapDur,
            meters: lapDist,
            avgKmh: lapAvgKmh,
            avgHr: lapAvgHr,
            ascentM: lapAsc
        )
        laps.append(summary)
        lapStartTime = Date()
        lapStartMeters = distanceM
        lapStartAscent = ascentM
        lapHrSum = 0; lapHrCount = 0; lapMovingSec = 0

        let hrPart = lapAvgHr > 0 ? " · ♥ \(lapAvgHr)" : ""
        showLapToast("已计第 \(summary.index) 圈 · 均速 \(String(format: "%.1f", lapAvgKmh))\(hrPart)")
        pushToRoundScreen()
        pushToWatch(force: true)
    }

    /// 切换圆屏骑行页（0 主码表盘 / 1 心率海拔曲线 / 2 骑行小地图 / 3 骑行音乐控）
    func setRoundCyclingPage(_ pageIdx: Int) {
        let clamped = max(0, min(3, pageIdx))
        currentRoundPage = clamped
        if BleLink.shared.isReady {
            BleLink.shared.send("#CYC_PG,\(clamped)")
        }
    }

    /// 准备结束骑行：冻结采样并弹出结束复盘保存框（用户可手动勾选写入 Apple 健身）
    func requestFinish() {
        guard isActive else { return }
        if isSimulated {
            discardRide()
            return
        }
        freezeForFinish()
    }

    /// 冻结采样准备复盘，供 WebMotorView 退场后再无缝弹 CyclingLiveView（避免 UIKit 双重 fullScreenCover 丢弃）
    func freezeForFinish() {
        guard isActive else { return }
        manualPaused = true
        syncPauseFlag()
        pendingFinishRide = buildFinalRideSnapshot()
        pushToRoundScreen(reliable: true)
        pushToWatch(force: true)
    }

    func presentFinishScreen() {
        guard isActive else { return }
        if pendingFinishRide == nil { freezeForFinish() }
        showLiveScreen = true
    }

    /// 用户在结束弹窗点击「继续骑行」取消结束
    func cancelFinish() {
        pendingFinishRide = nil
        manualPaused = false
        syncPauseFlag()
        pushToRoundScreen(reliable: true)
        pushToWatch(force: true)
    }

    /// 最终保存（可选写入 Apple 健身）并退出骑行态
    func confirmSave(saveToHealth: Bool, completion: @escaping (String?) -> Void) {
        var ride = pendingFinishRide ?? buildFinalRideSnapshot()
        ride.savedToHealth = saveToHealth
        RideRecorder.shared.saveCyclingRide(ride)
        teardownActiveSession()

        if saveToHealth {
            saveWorkoutToHealthKit(ride: ride) { errMsg in
                DispatchQueue.main.async { completion(errMsg) }
            }
        } else {
            completion(nil)
        }
    }

    /// 放弃本次骑行记录
    func discardRide() {
        teardownActiveSession()
    }

    private func teardownActiveSession() {
        sessionToken = UUID()
        tickTimer?.invalidate()
        tickTimer = nil
        locMgr.stopUpdatingLocation()
        locMgr.allowsBackgroundLocationUpdates = false
        altimeter.stopRelativeAltitudeUpdates()
        pendingFinishRide = nil
        showLiveScreen = false
        mode = .idle
        isSimulated = false
        isPaused = false
        autoPaused = false
        manualPaused = false
        bleSynced = false
        liveRouteCoordinate = nil
        headingDegrees = 0

        // 若由大码表主动结束路线骑行，联动停止 WebMotorSession
        if WebMotorSession.shared.running && WebMotorSession.shared.fitnessCyclingActive {
            WebMotorSession.shared.stop(sendCancel: true, triggerCyclingFinish: false)
        }

        // 0.16.2.243：可靠发送退出骑行指令，并在无独立导航时补发 "C" 彻底清屏回待机表盘，绝不卡在小地图
        if BleLink.shared.isReady {
            BleLink.shared.send("#CYC,0,0,0,0,0,0,0,0,0,0")
            if !NaviBridge.shared.navigating && !WebMotorSession.shared.running {
                BleLink.shared.dropNavigationTransient()
                BleLink.shared.send("C")
            }
        }
        // 通知 Watch 停止骑行体能训练（三通道保证送达）
        WatchNavBridge.shared.stopCycling()
        // 结束灵动岛骑行态（若未在导航中）
        if !NaviBridge.shared.navigating && !WebMotorSession.shared.running {
            NavLiveActivityBridge.update(dir: "A", dist: 0, road: "骑行结束", remainM: 0, eta: 0, speed: 0, state: "idle")
        }
    }

    private func resetState() {
        isPaused = false; autoPaused = false; manualPaused = false
        speedKmh = 0; avgSpeedKmh = 0; maxSpeedKmh = 0
        distanceM = 0; movingSec = 0; elapsedSec = 0
        elevationM = 0; gradePct = 0; ascentM = 0; descentM = 0
        estimatedPowerW = 0; kcal = 0
        liveHr = 0; avgHr = 0; maxHr = 0; hrZone = .z1
        zoneSeconds = [0, 0, 0, 0, 0]
        watchHrFresh = false
        liveCadence = 0; watchPowerW = 0; watchKcal = 0; watchDistM = 0; watchSpeedKmh = 0
        laps = []; lapToastText = nil; liveFixes = []; liveRouteCoordinate = nil; headingDegrees = 0
        lastFixLoc = nil; lowSpeedSince = nil
        baseAltM = nil; lastBaroRelM = nil; lastAscentRefM = nil
        gradeWindow = []; smoothedPower = 0
        hrSampleSum = 0; hrSampleCount = 0; lastWatchHrAt = nil; lastReliableHlt = ""
        powerSum = 0; powerSamples = 0
        lapStartMeters = 0; lapStartAscent = 0; lapHrSum = 0; lapHrCount = 0; lapMovingSec = 0
    }

    private func buildFinalRideSnapshot() -> RideRecorder.Ride {
        var r = RideRecorder.Ride(started: startedAt, ended: Date(), mode: mode == .route ? "路线骑行" : "健身骑行")
        r.fixes = liveFixes
        r.meters = distanceM
        r.isCycling = true
        r.movingSec = movingSec
        r.maxKmh = maxSpeedKmh
        r.ascentM = ascentM
        r.descentM = descentM
        r.avgHr = avgHr > 0 ? avgHr : nil
        r.maxHr = maxHr > 0 ? maxHr : nil
        r.kcal = kcal > 0 ? kcal : nil
        r.avgPowerW = powerSamples > 0 ? (powerSum / powerSamples) : nil
        r.zoneSeconds = zoneSeconds
        r.laps = laps
        return r
    }

    // MARK: - 1Hz 主心跳与融合推算

    private func onTick1Hz() {
        guard isActive else { return }
        let now = Date()
        let dt = min(3.0, max(0.2, now.timeIntervalSince(lastTickAt)))
        lastTickAt = now
        elapsedSec += dt

        // 检查 Watch 心率新鲜度（放宽至 25 秒防偶发抖动导致误清空）
        if let lastAt = lastWatchHrAt, now.timeIntervalSince(lastAt) <= 25 {
            watchHrFresh = true
        } else {
            watchHrFresh = false
        }

        // 自动暂停判断（模拟路线骑行不走 GPS 自动暂停）
        if !isSimulated && !manualPaused && profile.autoPauseEnabled {
            if speedKmh < profile.autoPauseKmh {
                if lowSpeedSince == nil { lowSpeedSince = now }
                if let since = lowSpeedSince, now.timeIntervalSince(since) >= 3.0 {
                    autoPaused = true
                }
            } else if speedKmh >= profile.autoPauseKmh + 0.8 {
                lowSpeedSince = nil
                autoPaused = false
            }
        }
        syncPauseFlag()

        if !isPaused {
            movingSec += dt
            lapMovingSec += dt
            if movingSec >= 1 {
                avgSpeedKmh = (distanceM / movingSec) * 3.6
            }
            if liveHr > 0 && watchHrFresh {
                let zIdx = max(0, min(4, hrZone.rawValue - 1))
                zoneSeconds[zIdx] += 1
            }
            // 物理估算功率 ePower（W）
            let v = max(0, speedKmh / 3.6)
            let gradeDec = gradePct / 100.0
            let fRollAndGrav = profile.totalMassKg * 9.80665 * (0.005 + gradeDec)
            let fAero = 0.5 * 1.225 * 0.36 * v * v
            let rawPower = max(0.0, v * (fRollAndGrav + fAero))
            smoothedPower = smoothedPower * 0.6 + rawPower * 0.4
            estimatedPowerW = v > 0.6 ? Int(smoothedPower.rounded()) : 0
            let activePower = displayPowerW
            if activePower > 0 {
                powerSum += activePower
                powerSamples += 1
            }
            // 若 Watch 尚未回传动态热量，则按机械效率 ~24% 估算 kcal；一旦 Watch 回传则直接以 Watch 热量为准
            if watchKcal <= 0 && activePower > 0 {
                kcal += Double(activePower) * dt / 1004.0
            }
        } else {
            estimatedPowerW = 0
        }

        pushToRoundScreen()
        pushToWatch()
        pushToLiveActivity()
    }

    private func syncPauseFlag() {
        isPaused = manualPaused || autoPaused
    }

    // MARK: - 气压计高度与坡度融合

    private func handleBarometer(relMeters: Double) {
        if let prev = lastBaroRelM {
            let delta = relMeters - prev
            if abs(delta) < 12.0 {
                elevationM += delta
                if let ref = lastAscentRefM {
                    let diff = elevationM - ref
                    if diff >= 0.8 {
                        if !isPaused { ascentM += diff }
                        lastAscentRefM = elevationM
                    } else if diff <= -0.8 {
                        if !isPaused { descentM += abs(diff) }
                        lastAscentRefM = elevationM
                    }
                } else {
                    lastAscentRefM = elevationM
                }
            }
        }
        lastBaroRelM = relMeters
    }

    private func updateGradeWindow() {
        gradeWindow.append((distM: distanceM, altM: elevationM))
        while gradeWindow.count > 2, let first = gradeWindow.first, (distanceM - first.distM) > 28.0 {
            gradeWindow.removeFirst()
        }
        guard let first = gradeWindow.first else { return }
        let dDist = distanceM - first.distM
        guard dDist >= 12.0 else { return }
        let rawGrade = max(-25.0, min(25.0, ((elevationM - first.altM) / dDist) * 100.0))
        gradePct = gradePct * 0.55 + rawGrade * 0.45
    }

    // MARK: - Watch ↔ iPhone ↔ 圆屏联动

    func receiveWatchHealth(hr: Int,
                            kcalFromWatch: Double?,
                            cadence: Int? = nil,
                            powerW: Int? = nil,
                            watchDistM: Double? = nil,
                            watchSpeedKmh: Double? = nil,
                            watchActive: Bool) {
        DispatchQueue.main.async {
            var changedForScreen = false
            if hr > 30 && hr < 240 {
                if self.liveHr != hr || !self.watchHrFresh { changedForScreen = true }
                self.liveHr = hr
                self.lastWatchHrAt = Date()
                self.watchHrFresh = true
                self.watchStatusText = "Watch 心率 \(hr)"
                self.hrZone = CyclingHRZone.from(hr: hr, maxHr: self.profile.effectiveMaxHr)
                // 仅在非暂停状态下累计均心率与极心率，实时心率在暂停和模拟骑行时均保持显示！
                if self.isActive && !self.isPaused {
                    self.hrSampleSum += hr
                    self.hrSampleCount += 1
                    self.avgHr = Int((Double(self.hrSampleSum) / Double(self.hrSampleCount)).rounded())
                    if hr > self.maxHr { self.maxHr = hr }
                    self.lapHrSum += hr
                    self.lapHrCount += 1
                }
            } else if watchActive {
                self.watchStatusText = "Watch 采集中"
            }
            // Watch HKLiveWorkoutBuilder.sumQuantity(.activeEnergyBurned) 本身即本次训练累计动态热量，直接采用无需减基准
            if let wk = kcalFromWatch, wk > 0, self.isActive {
                if Int(wk.rounded()) != Int(self.kcal.rounded()) { changedForScreen = true }
                self.watchKcal = max(self.watchKcal, wk)
                if self.watchKcal > self.kcal { self.kcal = self.watchKcal }
            }
            if let cad = cadence, cad >= 0, self.isActive {
                if cad > 0 || self.liveCadence > 0 {
                    if self.liveCadence != cad { changedForScreen = true }
                    self.liveCadence = cad
                }
            }
            if let pw = powerW, pw >= 0, self.isActive {
                if pw > 0 || self.watchPowerW > 0 {
                    if self.watchPowerW != pw { changedForScreen = true }
                    self.watchPowerW = pw
                }
            }
            if let wd = watchDistM, wd > 0, self.isActive {
                self.watchDistM = wd
                // 实路自由骑行若手机 GPS 弱/室内尚未累计里程，自动借用 Watch 骑行里程兜底
                if !self.isSimulated && self.mode == .free && !self.isPaused && (self.gpsAccuracyM < 0 || self.gpsAccuracyM > 45) && wd > self.distanceM {
                    self.distanceM = wd
                }
            }
            if let ws = watchSpeedKmh, ws >= 0, self.isActive {
                self.watchSpeedKmh = ws
                if !self.isSimulated && self.mode == .free && (self.gpsAccuracyM < 0 || self.gpsAccuracyM > 45) && ws > 0.8 {
                    self.speedKmh = ws
                    if !self.isPaused && ws > self.maxSpeedKmh && ws < 110 { self.maxSpeedKmh = ws }
                }
            }
            if changedForScreen && self.isActive {
                self.pushToRoundScreen(reliable: true)
            }
        }
    }

    func receiveWatchPing(active: Bool) {
        DispatchQueue.main.async {
            if self.watchHrFresh && self.liveHr > 0 { return }
            self.watchStatusText = active ? "Watch 已连" : "Watch 就绪"
        }
    }

    func handleWatchCommand(_ cmd: String) {
        DispatchQueue.main.async {
            guard self.isActive else { return }
            switch cmd {
            case "pause":
                if self.mode == .route && self.isSimulated {
                    WebMotorSession.shared.paused.toggle()
                }
                self.toggleManualPause()
            case "lap":
                self.recordLap()
            case "toggleMap":
                self.setRoundCyclingPage(self.currentRoundPage == 2 ? 0 : 2)
            case "end":
                if self.isSimulated {
                    if WebMotorSession.shared.running && WebMotorSession.shared.fitnessCyclingActive {
                        WebMotorSession.shared.stop(sendCancel: true, triggerCyclingFinish: false)
                        WebMotorSession.shared.dismissRequested = true
                    }
                    self.discardRide()
                } else if WebMotorSession.shared.running && WebMotorSession.shared.fitnessCyclingActive {
                    WebMotorSession.shared.stop(sendCancel: true, triggerCyclingFinish: true)
                } else {
                    self.showLiveScreen = true
                    self.requestFinish()
                }
            default:
                break
            }
        }
    }

    func handleRoundTouch(_ action: String) {
        DispatchQueue.main.async {
            guard self.isActive else { return }
            switch action {
            case "LAP":
                self.recordLap()
            case "PAUSE":
                self.toggleManualPause()
            default:
                break
            }
        }
    }

    private func pushToRoundScreen(forcePage: Int? = nil, reliable: Bool = false) {
        guard isActive else { return }
        guard BleLink.shared.isReady else {
            bleSynced = false
        liveRouteCoordinate = nil
        headingDegrees = 0
            return
        }
        let needFullSync = reliable || !bleSynced
        bleSynced = true
        tickCount += 1

        let cycLine = String(
            format: "#CYC,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d",
            mode.rawValue,
            isPaused ? 1 : 0,
            Int(distanceM.rounded()),
            Int(movingSec.rounded()),
            Int((avgSpeedKmh * 10.0).rounded()),
            Int((maxSpeedKmh * 10.0).rounded()),
            Int(elevationM.rounded()),
            Int((gradePct * 10.0).rounded()),
            Int(ascentM.rounded()),
            laps.count
        )
        let activePwr = displayPowerW
        let srcFlags = (watchHrFresh ? 1 : 0)
            | (liveCadence > 0 ? 2 : 0)
            | (hasRealPower ? 4 : 0)
            | (watchKcal > 0 ? 8 : 0)
            | (!hasRealPower && estimatedPowerW > 0 ? 16 : 0)
        let hltLine = String(
            format: "#HLT,%d,%d,%d,%d,%d,%d,%d,%d",
            watchHrFresh ? liveHr : 0,
            hrZone.rawValue,
            avgHr,
            maxHr,
            Int(kcal.rounded()),
            liveCadence,
            activePwr,
            srcFlags
        )
        // 0.16.2.244：首次进入/重连恢复/每 3 秒及体能数据变动时同时使用可靠 send 推送 #CYC 与 #HLT，
        // 杜绝模拟路线骑行高频传输地图块时 #HLT 被丢弃导致圆屏不显示心率/热量/踏频！
        if needFullSync || (tickCount % 3 == 0) {
            BleLink.shared.send(cycLine)
        } else {
            BleLink.shared.sendOnce(cycLine)
        }
        if needFullSync || (tickCount % 3 == 0) || hltLine != lastReliableHlt {
            lastReliableHlt = hltLine
            BleLink.shared.send(hltLine)
        } else {
            BleLink.shared.sendOnce(hltLine)
        }
        // 0.16.2.243 修复致命协议 Bug：圆屏车速指令为 "#v,<kmh>"；旧版发 "V,<kmh>"
        // 被固件当作转向指令误置 inNav=true，导致退出自由骑行后圆屏卡死在小地图！
        if !NaviBridge.shared.navigating && !WebMotorSession.shared.running {
            BleLink.shared.sendOnce("#v,\(Int(speedKmh.rounded()))")
        }
        if let fp = forcePage {
            BleLink.shared.send("#CYC_PG,\(fp)")
        } else if needFullSync {
            BleLink.shared.send("#CYC_PG,\(currentRoundPage)")
        }
    }

    private func pushToWatch(force: Bool = false) {
        guard isActive else { return }
        WatchNavBridge.shared.pushCycling(
            paused: isPaused,
            speed10: Int((speedKmh * 10.0).rounded()),
            avgSpeed10: Int((avgSpeedKmh * 10.0).rounded()),
            distM: Int(distanceM.rounded()),
            moveSec: Int(movingSec.rounded()),
            grade10: Int((gradePct * 10.0).rounded()),
            ascentM: Int(ascentM.rounded()),
            powerW: displayPowerW,
            kcal: Int(kcal.rounded()),
            lapN: currentLapNumber,
            roundPage: currentRoundPage,
            roundConnected: BleLink.shared.isReady,
            force: force
        )
    }

    private func pushToLiveActivity() {
        // 复用现有锁屏灵动岛（非导航时展示骑行心率/里程/时速）
        guard !NaviBridge.shared.navigating else { return }
        let hrTxt = watchHrFresh && liveHr > 0 ? "♥\(liveHr) \(hrZone.shortName)" : "坡度 \(String(format: "%+.1f%%", gradePct))"
        let roadTxt = isPaused ? "已暂停 · \(hrTxt)" : "\(hrTxt) · \(String(format: "%.1fkm", distanceM / 1000.0))"
        NavLiveActivityBridge.update(
            dir: "S",
            dist: Int(ascentM.rounded()),
            road: roadTxt,
            remainM: Int(distanceM.rounded()),
            eta: 0,
            speed: Int(speedKmh.rounded()),
            lights: 0,
            state: "nav"
        )
    }

    private func wakeWatchCyclingWorkout() {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let cfg = HKWorkoutConfiguration()
        cfg.activityType = .cycling
        cfg.locationType = .outdoor
        healthStore.startWatchApp(with: cfg) { _, _ in }
    }

    private func showLapToast(_ text: String) {
        lapToastWork?.cancel()
        lapToastText = text
        let work = DispatchWorkItem { [weak self] in self?.lapToastText = nil }
        lapToastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }

    // MARK: - 手动勾选写入 Apple 健身（HKWorkout + HKWorkoutRoute）

    private func saveWorkoutToHealthKit(ride: RideRecorder.Ride, completion: @escaping (String?) -> Void) {
        guard HKHealthStore.isHealthDataAvailable() else {
            completion("当前设备不支持 Apple 健康")
            return
        }
        var shareTypes: Set<HKSampleType> = [HKObjectType.workoutType(), HKSeriesType.workoutRoute()]
        if let distType = HKObjectType.quantityType(forIdentifier: .distanceCycling) { shareTypes.insert(distType) }
        if let energyType = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) { shareTypes.insert(energyType) }
        if let hrType = HKObjectType.quantityType(forIdentifier: .heartRate) { shareTypes.insert(hrType) }

        healthStore.requestAuthorization(toShare: shareTypes, read: shareTypes) { [weak self] ok, err in
            guard let self else { return }
            guard ok else {
                completion("未获得 Apple 健康写入权限（若使用免费自签证书不支持 HealthKit）：\(err?.localizedDescription ?? "")")
                return
            }
            let start = ride.started
            let end = ride.ended ?? Date()
            let energyQty = (ride.kcal ?? 0) > 0 ? HKQuantity(unit: .kilocalorie(), doubleValue: ride.kcal ?? 0) : nil
            let distQty = ride.meters > 0 ? HKQuantity(unit: .meter(), doubleValue: ride.meters) : nil

            let cfg = HKWorkoutConfiguration()
            cfg.activityType = .cycling
            cfg.locationType = .outdoor
            let builder = HKWorkoutBuilder(healthStore: self.healthStore, configuration: cfg, device: .local())
            builder.beginCollection(withStart: start) { startedOk, startErr in
                guard startedOk else {
                    completion("写入 Apple 健身失败：\(startErr?.localizedDescription ?? "")")
                    return
                }
                var samples: [HKSample] = []
                if let dq = distQty, let dt = HKQuantityType.quantityType(forIdentifier: .distanceCycling) {
                    samples.append(HKQuantitySample(type: dt, quantity: dq, start: start, end: end))
                }
                if let eq = energyQty, let et = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned) {
                    samples.append(HKQuantitySample(type: et, quantity: eq, start: start, end: end))
                }
                let finishBlock = {
                    builder.endCollection(withEnd: end) { _, _ in
                        builder.finishWorkout { workout, finErr in
                            guard let workout else {
                                completion("完成 Apple 健身记录失败：\(finErr?.localizedDescription ?? "")")
                                return
                            }
                            let locs = ride.fixes.map {
                                CLLocation(
                                    coordinate: CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng),
                                    altitude: $0.ele ?? 0,
                                    horizontalAccuracy: 10,
                                    verticalAccuracy: 10,
                                    timestamp: $0.time
                                )
                            }
                            guard locs.count >= 2 else { completion(nil); return }
                            let routeBuilder = HKWorkoutRouteBuilder(healthStore: self.healthStore, device: .local())
                            routeBuilder.insertRouteData(locs) { _, _ in
                                routeBuilder.finishRoute(with: workout, metadata: nil) { _, _ in
                                    completion(nil)
                                }
                            }
                        }
                    }
                }
                if samples.isEmpty {
                    finishBlock()
                } else {
                    builder.add(samples) { _, _ in finishBlock() }
                }
            }
        }
    }
}

// MARK: - CLLocationManagerDelegate

extension CyclingSession: CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isActive, let loc = locations.last else { return }
        gpsAccuracyM = loc.horizontalAccuracy
        guard loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 45,
              abs(loc.timestamp.timeIntervalSinceNow) < 12 else { return }

        // 初始化绝对海拔基线
        if baseAltM == nil && loc.verticalAccuracy >= 0 && loc.verticalAccuracy <= 35 {
            baseAltM = loc.altitude
            elevationM = loc.altitude
            lastAscentRefM = loc.altitude
        } else if !barometerAvailable && loc.verticalAccuracy >= 0 && loc.verticalAccuracy <= 25 {
            // 无气压计设备退化为 GPS 平滑海拔
            let newAlt = elevationM == 0 ? loc.altitude : (elevationM * 0.75 + loc.altitude * 0.25)
            if let ref = lastAscentRefM {
                let diff = newAlt - ref
                if diff >= 2.0 { if !isPaused { ascentM += diff }; lastAscentRefM = newAlt }
                else if diff <= -2.0 { if !isPaused { descentM += abs(diff) }; lastAscentRefM = newAlt }
            } else {
                lastAscentRefM = newAlt
            }
            elevationM = newAlt
        }

        // 实时速度（优先多普勒，无效时用位移推算）
        var spdMs = loc.speed >= 0 ? loc.speed : 0.0
        var stepDist = 0.0
        if let prev = lastFixLoc {
            let dt = loc.timestamp.timeIntervalSince(prev.timestamp)
            if dt > 0.2 {
                let d = loc.distance(from: prev)
                let estSpd = d / dt
                if estSpd < 35.0 {               // 自行车上限过滤跳点（126 km/h）
                    if loc.speed < 0 { spdMs = estSpd }
                    if !isPaused && d >= 1.5 {
                        stepDist = d
                    }
                }
            }
        }
        let kmh = spdMs * 3.6
        speedKmh = kmh < 0.8 ? 0 : (speedKmh * 0.35 + kmh * 0.65)
        if !isPaused && speedKmh > maxSpeedKmh && speedKmh < 110 {
            maxSpeedKmh = speedKmh
        }

        // 0.16.2.246：自由骑行第一人称地图旋转航向（优先 GPS 多普勒 course，否则用两点位移方位角）
        if mode == .free {
            let g = MapGeo.wgsToGcj(loc.coordinate.latitude, loc.coordinate.longitude)
            liveRouteCoordinate = CLLocationCoordinate2D(latitude: g.lat, longitude: g.lng)
            if loc.course >= 0 && spdMs > 0.6 {
                headingDegrees = loc.course
            } else if let prev = lastFixLoc, stepDist >= 3.0 {
                let dLng = (loc.coordinate.longitude - prev.coordinate.longitude) * cos(loc.coordinate.latitude * .pi / 180)
                let dLat = loc.coordinate.latitude - prev.coordinate.latitude
                let brg = atan2(dLng, dLat) * 180 / .pi
                headingDegrees = ((brg.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
            }
        }

        if stepDist > 0 {
            distanceM += stepDist
            updateGradeWindow()
        }

        // 写入轨迹采样点（至少间隔 3 米或 5 秒）
        let shouldAppend: Bool
        if let last = liveFixes.last {
            let d = CLLocation(latitude: last.lat, longitude: last.lng).distance(from: loc)
            shouldAppend = d >= 3.0 || loc.timestamp.timeIntervalSince(last.time) >= 5.0
        } else {
            shouldAppend = true
        }
        if shouldAppend && !isPaused {
            liveFixes.append(RideRecorder.Fix(
                lat: loc.coordinate.latitude,
                lng: loc.coordinate.longitude,
                time: loc.timestamp,
                speed: max(0, spdMs),
                ele: elevationM,
                grade: gradePct,
                hr: watchHrFresh && liveHr > 0 ? liveHr : nil,
                cadence: liveCadence > 0 ? liveCadence : nil,
                power: displayPowerW > 0 ? displayPowerW : nil,
                lap: currentLapNumber
            ))
        }
        lastFixLoc = loc
    }
}
