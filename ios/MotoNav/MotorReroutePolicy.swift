import Foundation

/// Monotonic, accuracy-aware confirmation and a bounded lease for one recalculation.
struct MotorReroutePolicy {
    static let requestTimeout: TimeInterval = 12
    // 0.16.2.220（审核 H4）：重算超时按 provider 放宽。海外算路单请求超时
    // Google 20s / OSRM 20s / Apple 系统决定，旧 watchdog 12s 必然先超时宣布
    // 保留原路线、请求却还在跑。海外给 45s（覆盖 TWO_WHEELER 失败→DRIVE
    // 串行两轮的常见耗时），国内高德维持 12s。
    static var rerouteTimeout: TimeInterval {
        Settings.shared.overseasNav ? 45 : requestTimeout
    }
    static func threshold(accuracy: Double) -> Double { max(25, min(80, accuracy * 1.6)) }
    private(set) var pending: UUID?
    private var startedAt = 0.0, nextAllowed = -Double.infinity
    private var firstOff: Double?, lastFix: Double?, count = 0

    mutating func reset() { self = MotorReroutePolicy() }
    mutating func observe(offset: Double, accuracy: Double, now: Double) -> Bool {
        guard offset.isFinite, offset >= 0, accuracy.isFinite, (0...60).contains(accuracy), now.isFinite else {   // 0.16.2.220（H5）：与 onFix/tracker 统一 60m 门槛
            firstOff = nil; count = 0; return false
        }
        if let previous = lastFix {
            if now <= previous { return false }
            if now - previous > 3 { firstOff = nil; count = 0 }
        }
        lastFix = now
        guard pending == nil else { return false }
        guard offset > Self.threshold(accuracy: accuracy) else { firstOff = nil; count = 0; return false }
        if firstOff == nil { firstOff = now }
        count += 1
        return count >= 2 && now - (firstOff ?? now) >= 0.8 && now >= nextAllowed
    }
    mutating func begin(now: Double) -> UUID? {
        guard pending == nil, now.isFinite, now >= nextAllowed else { return nil }
        let id = UUID(); pending = id; startedAt = now; firstOff = nil; count = 0
        return id
    }
    func expired(now: Double) -> UUID? {
        guard let id = pending, now.isFinite, now - startedAt >= Self.rerouteTimeout else { return nil }
        return id
    }
    @discardableResult mutating func finish(_ id: UUID, now: Double, success: Bool) -> Bool {
        guard pending == id else { return false }
        pending = nil; firstOff = nil; count = 0
        nextAllowed = now + (success ? 6 : 8)
        return true
    }
}
