import Foundation
import WatchConnectivity
import WatchKit

/// 手表端唯一的真源：手机每秒推一次 applicationContext，这里做显示、保活与方向震动。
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

    // 腾讯红绿灯读秒（手机 TencentLightBridge 推来；lcState: 0红/1绿，-99 无数据）
    @Published private(set) var lcState = -99
    @Published private(set) var lcSec = -1
    @Published private(set) var lcDist = -1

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
    /// 前后轮胎压低于阈值（阈值来自手机设置，默认低压线）
    var tpFrontLow: Bool { tpFrontValid && tpLowKpa > 0 && tpFrontKpa < tpLowKpa }
    var tpRearLow: Bool { tpRearValid && tpLowKpa > 0 && tpRearKpa < tpLowKpa }

    /// 「2.3 / 2.5」：缺一侧显示 --。
    var tpText: String {
        func bar(_ kpa: Int, _ ok: Bool) -> String {
            ok ? String(format: "%.1f", Double(kpa) / 100.0) : "--"
        }
        return "\(bar(tpFrontKpa, tpFrontValid)) / \(bar(tpRearKpa, tpRearValid))"
    }

    /// 三层转向提醒：400m 预告 / 150m 准备 / 50m 立即转弯。
    private let thresholds = [400, 150, 50]
    private var fired = [false, false, false]
    private var lastSeg = -1
    private var staleToken = 0
    private var lastNavState = false

    func activate() {
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        s.delegate = self
        s.activate()
        diag("watch activate called")
    }

    private func diag(_ s: String) {
        NSLog("MotoNavWatchDiag \(s)")
        if let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            let url = dir.appendingPathComponent("watch_diag.log")
            let line = "\(Date()) \(s)\n"
            if let fh = FileHandle(forWritingAtPath: url.path) {
                fh.seekToEndOfFile()
                fh.write(line.data(using: .utf8)!)
                fh.closeFile()
            } else {
                try? line.data(using: .utf8)?.write(to: url)
            }
        }
    }

    /// 待机页「测试震动」按钮：演示左转/右转或标准触感。
    func testHaptic(dir: String = "R") {
        fire(level: 1, dir: dir)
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
        // 红绿灯读秒：手机每次推都带；缺键（旧版手机）保持原值，8 秒内手机端也会过期
        if ctx["lc"] != nil {
            lcState = intVal(ctx["lc"])
            lcSec = intVal(ctx["lcSec"])
            lcDist = intVal(ctx["lcDist"])
        }
        // 胎压：手机每次推都带上；缺键（旧版手机）时保持上次值不动。
        if ctx["tpF"] != nil { tpFrontKpa = intVal(ctx["tpF"]) }
        if ctx["tpR"] != nil { tpRearKpa = intVal(ctx["tpR"]) }
        if ctx["tpLow"] != nil { tpLowKpa = intVal(ctx["tpLow"]) }
        if ctx["tpAge"] != nil { tpAge = intVal(ctx["tpAge"]) }

        // 导航态切换时精确启停保活（不浪费待机电量与 1h 额度）
        let isNav = (st == "nav")
        if isNav {
            RuntimeKeeper.shared.startNavigation()
        } else {
            RuntimeKeeper.shared.stopNavigation()
            if st == "arrive" && lastNavState {
                WKInterfaceDevice.current().play(.success)
            }
        }
        lastNavState = isNav

        pulseIfNeeded()
        pulseTpIfNeeded()
        scheduleStale()

        // 表盘 Complication：附带剩余里程/ETA/胎压低压标记
        let tpLow = tpFrontLow || tpRearLow
        ComplicationProvider.ComplicationSync.push(
            dir: d, dist: m, road: r, angle: angle,
            nav: isNav,
            tp: tpAnyValid ? tpText : nil,
            tpLow: tpLow,
            remainM: remainM,
            eta: eta,
            speed: speed,
            force: st != "nav"
        )
    }

    private func intVal(_ v: Any?) -> Int {
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let d = v as? Double { return Int(d) }
        return 0
    }

    private func pulseIfNeeded() {
        guard state == "nav" else { fired = [false, false, false]; return }
        // 换路口（seg 变化）重置三层标记，让每个路口都有完整提醒。
        if seg != lastSeg {
            lastSeg = seg
            fired = [false, false, false]
        }
        guard dist >= 0 else { return }
        // 普通直行路口不乱震，只对真正变向/分叉/掉头/终点触发盲操触感。
        guard dir != "S" else { return }
        for (i, t) in thresholds.enumerated() where !fired[i] {
            if dist <= t {
                fired[i] = true
                fire(level: i, dir: dir)
            }
        }
    }

    /// 复刻 Apple Maps 盲操方向震感：
    /// - 右转 / 靠右：高频轻快短连震（哒-哒-哒，.directionUp）
    /// - 左转 / 靠左：低沉成对双拍震（咚-咚 · 咚-咚，.directionDown）
    /// - 掉头：三连强提醒（.notification + .directionDown + .notification）
    /// - 临近终点：.success
    private func fire(level: Int, dir: String) {
        switch dir {
        case "R", "SR":
            if level == 0 {
                // 400m 预告：轻快 2 连震
                playSequence([(.directionUp, 0.0), (.directionUp, 0.12)])
            } else if level == 1 {
                // 150m 准备：高频 3 连震
                playSequence([(.directionUp, 0.0), (.directionUp, 0.11), (.directionUp, 0.22)])
            } else {
                // 50m 立即右转：两组高频 3 连震
                playSequence([
                    (.directionUp, 0.0), (.directionUp, 0.11), (.directionUp, 0.22),
                    (.directionUp, 0.52), (.directionUp, 0.63), (.directionUp, 0.74)
                ])
            }
        case "L", "SL":
            if level == 0 {
                // 400m 预告：沉稳单组双拍
                playSequence([(.directionDown, 0.0), (.directionDown, 0.20)])
            } else if level == 1 {
                // 150m 准备：沉稳两组双拍（咚-咚 · 咚-咚）
                playSequence([
                    (.directionDown, 0.0), (.directionDown, 0.18),
                    (.directionDown, 0.50), (.directionDown, 0.68)
                ])
            } else {
                // 50m 立即左转：强双拍 + 提示确认
                playSequence([
                    (.retry, 0.0), (.directionDown, 0.18),
                    (.retry, 0.52), (.directionDown, 0.70)
                ])
            }
        case "U":
            if level == 0 {
                playSequence([(.notification, 0.0)])
            } else {
                playSequence([(.notification, 0.0), (.directionDown, 0.28), (.notification, 0.56)])
            }
        case "A":
            playSequence([(.success, 0.0)])
        default:
            break
        }
    }

    private func playSequence(_ steps: [(WKHapticType, TimeInterval)]) {
        for (type, delay) in steps {
            if delay <= 0 {
                WKInterfaceDevice.current().play(type)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    WKInterfaceDevice.current().play(type)
                }
            }
        }
    }

    /// 胎压异常进入低压瞬间触发双连强警告，恢复后可再次提醒。
    private func pulseTpIfNeeded() {
        let low = tpFrontLow || tpRearLow
        guard low else { tpWarned = false; return }
        guard !tpWarned else { return }
        tpWarned = true
        playSequence([(.failure, 0.0), (.failure, 0.45)])
    }

    /// 手机断开或导航退出后 25 秒没有新帧就回到待机，同时释放保活会话。
    private func scheduleStale() {
        staleToken += 1
        let token = staleToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self, self.staleToken == token else { return }
            if self.state == "nav" {
                self.state = "idle"
                self.lastNavState = false
                RuntimeKeeper.shared.stopNavigation()
            }
        }
    }
}

extension WatchNaviModel: WCSessionDelegate {
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        diag("watch activation state=\(activationState.rawValue) err=\(error?.localizedDescription ?? "nil") phoneReachable=\(session.isReachable)")
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        diag("watch received applicationContext keys=\(applicationContext.count) state=\(applicationContext["state"] ?? "?")")
        DispatchQueue.main.async { self.apply(applicationContext) }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        diag("watch received message keys=\(message.count) state=\(message["state"] ?? "?")")
        DispatchQueue.main.async { self.apply(message) }
    }
}
