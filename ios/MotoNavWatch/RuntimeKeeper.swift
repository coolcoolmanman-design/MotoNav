import Foundation
import WatchKit
import HealthKit

/// Watch 导航保活管理器（双层自动降级）：
/// 1. 优先使用 HKWorkoutSession（不写入健身数据，结束直接 end），支持无限时长后台保活、
///    熄屏不自动退回表盘、抬腕秒见导航箭头、任意时刻精准震动。
/// 2. 若侧载签名未包含 HealthKit 权限或授权失败，自动无缝降级到 WKExtendedRuntimeSession
///    （mindfulness 模式，单次满血 1 小时），绝不闪退。
final class RuntimeKeeper: NSObject, ObservableObject {
    static let shared = RuntimeKeeper()

    enum Mode: String {
        case idle = "待机"
        case workout = "HK常驻"
        case extended = "1h保活"
    }

    @Published private(set) var mode: Mode = .idle

    private let healthStore = HKHealthStore()
    private var workoutSession: HKWorkoutSession?
    private var extendedSession: WKExtendedRuntimeSession?
    private var activeNavigation = false
    private var healthAuthRequested = false

    /// 兼容旧调用：App 启动待机时不再空耗保活额度，只预请求一次 HealthKit 授权（若可用）。
    func start() {
        requestHealthAuthIfNeeded()
    }

    /// 进入导航（state == "nav"）时调用：优先启动 HKWorkoutSession，失败自动降级到 mindfulness。
    func startNavigation() {
        activeNavigation = true
        if workoutSession != nil || mode == .workout { return }
        if tryStartWorkoutSession() {
            stopExtendedSession()
            mode = .workout
            return
        }
        startExtendedSession()
    }

    /// 退出导航 / 到达 / 超时待机时调用：立即释放会话，不污染健身记录，不空耗电量。
    func stopNavigation() {
        activeNavigation = false
        stopWorkoutSession()
        stopExtendedSession()
        mode = .idle
    }

    // MARK: - HealthKit Workout Session（无限时长保活，不保存运动记录）

    private func requestHealthAuthIfNeeded() {
        guard !healthAuthRequested, HKHealthStore.isHealthDataAvailable() else { return }
        healthAuthRequested = true
        let shareTypes: Set<HKSampleType> = [HKObjectType.workoutType()]
        healthStore.requestAuthorization(toShare: shareTypes, read: []) { _, _ in }
    }

    private func tryStartWorkoutSession() -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else { return false }
        requestHealthAuthIfNeeded()
        do {
            let config = HKWorkoutConfiguration()
            config.activityType = .other
            config.locationType = .outdoor
            let ws = try HKWorkoutSession(healthStore: healthStore, configuration: config)
            ws.delegate = self
            ws.startActivity(with: Date())
            workoutSession = ws
            return true
        } catch {
            workoutSession = nil
            return false
        }
    }

    private func stopWorkoutSession() {
        guard let ws = workoutSession else { return }
        workoutSession = nil
        ws.delegate = nil
        ws.end()
    }

    // MARK: - WKExtendedRuntimeSession（mindfulness 满血 1 小时降级保活）

    private func startExtendedSession() {
        guard activeNavigation else { return }
        if let s = extendedSession, s.state == .running || s.state == .scheduled {
            mode = .extended
            return
        }
        let s = WKExtendedRuntimeSession()
        s.delegate = self
        s.start()
        extendedSession = s
        mode = .extended
    }

    private func stopExtendedSession() {
        guard let s = extendedSession else { return }
        extendedSession = nil
        s.delegate = nil
        if s.state == .running || s.state == .scheduled {
            s.invalidate()
        }
    }

    private func restartExtendedSoon() {
        extendedSession = nil
        guard activeNavigation else { mode = .idle; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.activeNavigation, self.workoutSession == nil else { return }
            self.startExtendedSession()
        }
    }
}

extension RuntimeKeeper: HKWorkoutSessionDelegate {
    func workoutSession(_ workoutSession: HKWorkoutSession,
                        didChangeTo toState: HKWorkoutSessionState,
                        from fromState: HKWorkoutSessionState,
                        date: Date) {
        DispatchQueue.main.async {
            if toState == .running {
                self.mode = .workout
            } else if toState == .ended && self.workoutSession === workoutSession {
                self.workoutSession = nil
                if self.activeNavigation {
                    self.startExtendedSession()
                } else {
                    self.mode = .idle
                }
            }
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        DispatchQueue.main.async {
            if self.workoutSession === workoutSession {
                self.workoutSession = nil
            }
            if self.activeNavigation {
                self.startExtendedSession()
            } else {
                self.mode = .idle
            }
        }
    }
}

extension RuntimeKeeper: WKExtendedRuntimeSessionDelegate {
    func extendedRuntimeSessionDidStart(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        DispatchQueue.main.async {
            if self.workoutSession == nil { self.mode = .extended }
        }
    }

    func extendedRuntimeSessionWillExpire(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        DispatchQueue.main.async { self.restartExtendedSoon() }
    }

    func extendedRuntimeSession(_ extendedRuntimeSession: WKExtendedRuntimeSession,
                                didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason,
                                error: Error?) {
        DispatchQueue.main.async {
            if reason == .expired {
                self.restartExtendedSoon()
            } else {
                self.extendedSession = nil
                if self.workoutSession == nil { self.mode = .idle }
            }
        }
    }
}
