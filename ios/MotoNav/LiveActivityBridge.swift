import Foundation
import ActivityKit

// 0.16.2.167：主 app 侧 Live Activity 生命周期管理。
// 只在导航中活跃：1Hz 节流更新；抵达后保留 8 秒再自动收起，主动退出立即收起。
// Attributes 字段与 MotoNavWidget/MotoNavWidget.swift 内定义保持 100% 一致。

struct NavActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var dir: String      // S/L/R/SL/SR/U/A
        var dist: Int        // 到路口距离（米）
        var road: String     // 当前路名
        var remainM: Int     // 全程剩余（米）
        var eta: String      // 预计到达 HH:mm
        var speed: Int       // 车速 km/h
        var tp: String       // 胎压「前/后」bar，--/-- 表示无读数
        var tpLow: Bool      // 胎压低压告警
        var lights: Int      // 剩余红绿灯数
    }
}

@available(iOS 16.2, *)
private final class NavLiveActivityCore {
    static let shared = NavLiveActivityCore()
    private var activity: Activity<NavActivityAttributes>?
    private var lastAt = Date.distantPast
    private var startedAt = Date.distantPast

    /// 胎压「前/后」bar 文本与低压状态；任一轮没有读数或数据超过 5 分钟显示 --。
    private func tpInfo() -> (text: String, low: Bool) {
        let t = TpmsManager.shared
        let age = t.lastAdvAt.map { Int(Date().timeIntervalSince($0)) } ?? -1
        let fresh = age >= 0 && age < 300
        func valid(_ r: TpmsManager.Reading?) -> Bool {
            guard let r = r else { return false }
            return r.kpa > 0 && fresh
        }
        func bar(_ r: TpmsManager.Reading?) -> String {
            guard valid(r), let r = r else { return "--" }
            return String(format: "%.1f", Double(r.kpa) / 100.0)
        }
        let lowKpa = t.lowKpa
        let fLow = valid(t.front) && lowKpa > 0 && (t.front?.kpa ?? 0) < lowKpa
        let rLow = valid(t.rear) && lowKpa > 0 && (t.rear?.kpa ?? 0) < lowKpa
        return ("\(bar(t.front))/\(bar(t.rear))", fLow || rLow)
    }

    private func etaText(_ v: Int) -> String {
        v <= 0 ? "" : String(format: "%02d:%02d", v / 100, v % 100)
    }

    func update(dir: String, dist: Int, road: String, remainM: Int,
                eta: Int, speed: Int, lights: Int, state: String) {
        guard state == "nav" else { end(arrived: state == "arrive"); return }
        let enabled = ActivityAuthorizationInfo().areActivitiesEnabled
        guard enabled else {
            NavLiveActivityBridge.diagText = "LA：系统未授权/低电量模式（areActivitiesEnabled=false）"
            return
        }
        let tp = tpInfo()
        let st = NavActivityAttributes.ContentState(
            dir: dir, dist: dist, road: road,
            remainM: remainM, eta: etaText(eta), speed: speed,
            tp: tp.text, tpLow: tp.low, lights: lights
        )
        if let a = activity {
            let now = Date()
            guard now.timeIntervalSince(lastAt) >= 1.0 else { return }
            lastAt = now
            Task { await a.update(ActivityContent(state: st, staleDate: nil)) }
            NavLiveActivityBridge.diagText = "LA：运行中 ✓（已启动 \(Int(now.timeIntervalSince(startedAt)))s）"
        } else {
            do {
                activity = try Activity.request(
                    attributes: NavActivityAttributes(),
                    content: ActivityContent(state: st, staleDate: nil)
                )
                startedAt = Date()
                NavLiveActivityBridge.diagText = "LA：已启动 ✓ 看锁屏/灵动岛"
            } catch {
                activity = nil
                NavLiveActivityBridge.diagText = "LA：启动失败 ✗ \(error.localizedDescription)"
            }
        }
    }

    func end(arrived: Bool) {
        guard let a = activity else { return }
        activity = nil
        let tp = tpInfo()
        let st = NavActivityAttributes.ContentState(
            dir: "A", dist: 0,
            road: arrived ? "已到达目的地" : "导航结束",
            remainM: 0, eta: "", speed: 0,
            tp: tp.text, tpLow: tp.low, lights: 0
        )
        let policy: ActivityUIDismissalPolicy = arrived
            ? .after(Date().addingTimeInterval(8))
            : .immediate
        Task {
            await a.end(ActivityContent(state: st, staleDate: nil), dismissalPolicy: policy)
        }
    }
}

/// 顶层入口：调用方无需关心系统版本（主 app 部署目标 15.0）。
enum NavLiveActivityBridge {
    /// 调试卡里显示 Live Activity 真实状态（类型名匹配 / 系统授权 / request 结果）。
    static var diagText = "LA：等待导航（iOS 16.2+，锁屏/灵动岛）"

    static func update(dir: String, dist: Int, road: String, remainM: Int,
                       eta: Int, speed: Int, lights: Int = 0, state: String) {
        guard #available(iOS 16.2, *) else { return }
        NavLiveActivityCore.shared.update(
            dir: dir, dist: dist, road: road,
            remainM: remainM, eta: eta, speed: speed, lights: lights, state: state
        )
    }
}
