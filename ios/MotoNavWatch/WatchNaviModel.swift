import Foundation
import WatchConnectivity
import WatchKit

/// 手表端唯一的真源：手机每秒推一次 applicationContext，这里只做显示与震动。
/// 字段：state(nav/arrive/idle)、dir(S/L/R/SL/SR/U/A)、dist(到路口米)、road(当前路名)、seg(路段序号)
///      angle(实际转弯角)、remainM(剩余里程)、eta(HHMM)、speed(km/h)、lights(剩余红绿灯)
final class WatchNaviModel: NSObject, ObservableObject {
    static let shared = WatchNaviModel()

    @Published private(set) var state = "idle"
    @Published private(set) var dir = "S"
    @Published private(set) var dist = -1
    @Published private(set) var road = ""
    @Published private(set) var seg = -1
    @Published private(set) var angle = 0
    @Published private(set) var remainM = 0
    @Published private(set) var eta = 0
    @Published private(set) var speed = 0
    @Published private(set) var lights = 0

    // MARK: 胎压（手机 TpmsManager 推来；-1 = 没有该轮读数）
    @Published private(set) var tpFrontKpa = -1
    @Published private(set) var tpRearKpa = -1
    @Published private(set) var tpLowKpa = 0
    /// 距手机上次解出读数的秒数（-1 = 从没收到）
    @Published private(set) var tpAge = -1
    private var tpWarned = false

    /// 读数可用：有值且不超过 5 分钟（气嘴一般 30s~1min 一帧，太久说明车没在附近）。
    var tpFrontValid: Bool { tpFrontKpa > 0 && tpAge >= 0 && tpAge < 300 }
    var tpRearValid: Bool { tpRearKpa > 0 && tpAge >= 0 && tpAge < 300 }
    var tpAnyValid: Bool { tpFrontValid || tpRearValid }
    /// 前轮胎压低于阈值（阈值来自手机设置，默认低压线）
    var tpFrontLow: Bool { tpFrontValid && tpLowKpa > 0 && tpFrontKpa < tpLowKpa }
    var tpRearLow: Bool { tpRearValid && tpLowKpa > 0 && tpRearKpa < tpLowKpa }

    /// 「2.3 / 2.5 bar」：缺一侧显示 --。
    var tpText: String {
        func bar(_ kpa: Int, _ ok: Bool) -> String {
            ok ? String(format: "%.1f", Double(kpa) / 100.0) : "--"
        }
        return "\(bar(tpFrontKpa, tpFrontValid)) / \(bar(tpRearKpa, tpRearValid))"
    }

    /// 三层提醒：500 / 180 / 50 米。改成「距离降到阈值以下」的边沿触发，
    /// 不再依赖 dir（直行路口同样提醒），也不再靠 stage 累加（曾导致跳过阈值后永久静默）。
    private let thresholds = [500, 180, 50]
    private var fired = [false, false, false]
    private var lastSeg = -1
    private var staleToken = 0

    func activate() {
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        s.delegate = self
        s.activate()
    }

    /// 待机页「测试震动」按钮：立刻验证手表硬件与触感 API 是否正常。
    func testHaptic() {
        WKInterfaceDevice.current().play(.notification)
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
        angle = intVal(ctx["angle"])
        remainM = intVal(ctx["remainM"])
        eta = intVal(ctx["eta"])
        speed = intVal(ctx["speed"])
        lights = intVal(ctx["lights"])
        // 胎压：手机每次推都带上；缺键（旧版手机）时保持上次值不动。
        if ctx["tpF"] != nil { tpFrontKpa = intVal(ctx["tpF"]) }
        if ctx["tpR"] != nil { tpRearKpa = intVal(ctx["tpR"]) }
        if ctx["tpLow"] != nil { tpLowKpa = intVal(ctx["tpLow"]) }
        if ctx["tpAge"] != nil { tpAge = intVal(ctx["tpAge"]) }
        pulseIfNeeded()
        pulseTpIfNeeded()
        scheduleStale()
        // 表盘 Complication：每帧存快照，时间线刷新限流在 ComplicationSync 内部。
        ComplicationProvider.ComplicationSync.push(dir: d, dist: m, road: r, angle: angle,
                                                   nav: st == "nav",
                                                   tp: tpAnyValid ? tpText : nil)
    }

    private func intVal(_ v: Any?) -> Int {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let d = v as? Double { return Int(d) }
        return 0
    }

    private func pulseIfNeeded() {
        guard state == "nav" else { fired = [false, false, false]; return }
        // 换行路口（seg 变化）重置三层标记，让每个路口都有完整提醒。
        if seg != lastSeg {
            lastSeg = seg
            fired = [false, false, false]
        }
        guard dist >= 0 else { return }
        for (i, t) in thresholds.enumerated() where !fired[i] {
            if dist <= t {
                fired[i] = true
                fire(i)
            }
        }
    }

    /// 三层全部换成明显触感：原来 .click / .retry 在骑行中几乎感觉不到。
    private func fire(_ level: Int) {
        let device = WKInterfaceDevice.current()
        switch level {
        case 0: device.play(.notification)   // 500m：标准通知
        case 1: device.play(.success)        // 180m：双次成功触感，明显
        default:                             // 50m：两次连震，最强提醒
            device.play(.failure)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                WKInterfaceDevice.current().play(.notification)
            }
        }
    }

    /// 胎压异常只提醒一次（进入低压状态那一刻），恢复后可以再次提醒。
    private func pulseTpIfNeeded() {
        let low = tpFrontLow || tpRearLow
        guard low else { tpWarned = false; return }
        guard !tpWarned else { return }
        tpWarned = true
        WKInterfaceDevice.current().play(.notification)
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
