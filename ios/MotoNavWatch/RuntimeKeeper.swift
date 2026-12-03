import Foundation
import WatchKit

/// 抬腕看箭头是主动行为，震动才是这版的重点：手放下（屏幕熄灭）时也要能震。
/// 免费开发者账号拿不到 HealthKit，用不了 HKWorkoutSession，只能开扩展运行时保活。
/// 单次会话有系统上限（约 1 小时），过期后自动续一次。
final class RuntimeKeeper: NSObject, WKExtendedRuntimeSessionDelegate {
    static let shared = RuntimeKeeper()

    private var session: WKExtendedRuntimeSession?

    func start() {
        if let s = session, s.state == .running || s.state == .scheduled { return }
        let s = WKExtendedRuntimeSession()
        s.delegate = self
        s.start()
        session = s
    }

    private func restartSoon() {
        session = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.start()
        }
    }

    func extendedRuntimeSessionDidStart(_ extendedRuntimeSession: WKExtendedRuntimeSession) {}

    func extendedRuntimeSessionWillExpire(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        restartSoon()
    }

    func extendedRuntimeSession(_ extendedRuntimeSession: WKExtendedRuntimeSession,
                                didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason,
                                error: Error?) {
        if reason == .expired { restartSoon() } else { session = nil }
    }
}
