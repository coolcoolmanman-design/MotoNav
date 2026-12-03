import Foundation
import WatchConnectivity
import WatchKit

/// 手表端唯一的真源：手机每秒推一次 applicationContext，这里只做显示与震动。
/// 字段：state(nav/arrive/idle)、dir(S/L/R/SL/SR/U/A)、dist(到路口米)、road(当前路名)、seg(路段序号)
final class WatchNaviModel: NSObject, ObservableObject {
    static let shared = WatchNaviModel()

    @Published private(set) var state = "idle"
    @Published private(set) var dir = "S"
    @Published private(set) var dist = -1
    @Published private(set) var road = ""
    @Published private(set) var seg = -1

    /// 分三层提醒：远处轻点、中距三连、临近强提示。同一路段只走一次。
    private let thresholds = [500, 180, 50]
    private var stage = 0
    private var lastSeg = -1
    private var lastDir = ""
    private var lastHapticAt = Date.distantPast
    private var staleToken = 0

    func activate() {
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        s.delegate = self
        s.activate()
    }

    fileprivate func apply(_ ctx: [String: Any]) {
        let st = (ctx["state"] as? String) ?? "nav"
        let d = (ctx["dir"] as? String) ?? "S"
        let m = intVal(ctx["dist"])
        let s = intVal(ctx["seg"])
        let r = (ctx["road"] as? String) ?? ""
        state = st
        dir = d
        dist = m
        seg = s
        road = r
        pulseIfNeeded()
        scheduleStale()
    }

    private func intVal(_ v: Any?) -> Int {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let d = v as? Double { return Int(d) }
        return -1
    }

    private func pulseIfNeeded() {
        guard state == "nav" else { stage = 0; return }
        if seg != lastSeg || dir != lastDir {
            lastSeg = seg
            lastDir = dir
            stage = 0
        }
        guard dir != "S", dist >= 0 else { return }
        while stage < thresholds.count && dist <= thresholds[stage] {
            fire(stage)
            stage += 1
        }
    }

    private func fire(_ level: Int) {
        // 路口密集时不要连成一片，最少间隔 1.2 秒
        guard Date().timeIntervalSince(lastHapticAt) > 1.2 else { return }
        lastHapticAt = Date()
        let device = WKInterfaceDevice.current()
        switch level {
        case 0: device.play(.click)
        case 1: device.play(.retry)
        default: device.play(.notification)
        }
    }

    /// 手机断开或导航退出后 25 秒没有新帧就回到待机，避免停在最后一次路口不动。
    private func scheduleStale() {
        staleToken += 1
        let token = staleToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self, self.staleToken == token else { return }
            if self.state == "nav" { self.state = "idle" }
        }
    }
}

extension WatchNaviModel: WCSessionDelegate {
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        DispatchQueue.main.async { self.apply(applicationContext) }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        DispatchQueue.main.async { self.apply(message) }
    }
}
