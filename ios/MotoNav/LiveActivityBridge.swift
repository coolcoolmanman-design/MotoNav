import Foundation
import ActivityKit

// 中成本 .159：主 app 侧 Live Activity 生命周期管理。
// 只在导航中活跃：1Hz 节流更新；导航结束/到达立即 end。
// Attributes 字段与 MotoNavWidget/MotoNavWidget.swift 内定义保持一致。

/// 与手表推送共用一套数据；两个 target 各自独立定义，字段必须一致。
struct NavActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var dir: String
        var dist: Int
        var road: String
        var remainM: Int
        var eta: String
        var speed: Int
        var tp: String
    }
}

@available(iOS 16.2, *)
private final class NavLiveActivityCore {
    static let shared = NavLiveActivityCore()
    private var activity: Activity<NavActivityAttributes>?
    private var lastAt = Date.distantPast
    private var startedAt = Date.distantPast

    /// 胎压「前/后」bar 文本；任一轮没有读数或数据超过 5 分钟显示 --。
    private func tpText() -> String {
        let t = TpmsManager.shared
        let age = t.lastAdvAt.map { Int(Date().timeIntervalSince($0)) } ?? -1
        func bar(_ r: TpmsManager.Reading?) -> String {
            guard let r = r, r.kpa > 0, age >= 0, age < 300 else { return "--" }
            return String(format: "%.1f", Double(r.kpa) / 100.0)
        }
        return "\(bar(t.front))/\(bar(t.rear))"
    }

    private func etaText(_ v: Int) -> String {
        v <= 0 ? "" : String(format: "%02d:%02d", v / 100, v % 100)
    }

    func update(dir: String, dist: Int, road: String, remainM: Int, eta: Int, speed: Int, state: String) {
        guard state == "nav" else { end(arrived: state == "arrive"); return }
        let enabled = ActivityAuthorizationInfo().areActivitiesEnabled
        guard enabled else {
            NavLiveActivityBridge.diagText = "LA：系统未授权/低电量模式（areActivitiesEnabled=false）"
            return
        }
        let st = NavActivityAttributes.ContentState(dir: dir, dist: dist, road: road,
                                            remainM: remainM, eta: etaText(eta), speed: speed,
                                            tp: tpText())
        if let a = activity {
            let now = Date()
            guard now.timeIntervalSince(lastAt) >= 1.0 else { return }
            lastAt = now
            Task { await a.update(ActivityContent(state: st, staleDate: nil)) }
            NavLiveActivityBridge.diagText = "LA：运行中 ✓（已启动 \(Int(now.timeIntervalSince(startedAt)))s）"
        } else {
            do {
                activity = try Activity.request(attributes: NavActivityAttributes(),
                                                content: ActivityContent(state: st, staleDate: nil))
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
        let st = NavActivityAttributes.ContentState(dir: "A", dist: 0,
                                            road: arrived ? "已到达" : "导航结束",
                                            remainM: 0, eta: "", speed: 0, tp: "")
        Task {
            await a.end(ActivityContent(state: st, staleDate: nil), dismissalPolicy: .immediate)
        }
    }
}

/// 顶层入口：调用方无需关心系统版本（主 app 部署目标 15.0）。
enum NavLiveActivityBridge {
    /// 调试卡里显示 Live Activity 真实状态（类型名匹配 / 系统授权 / request 结果）。
    static var diagText = "LA：等待导航（iOS 16.2+，锁屏/灵动岛）"

    static func update(dir: String, dist: Int, road: String, remainM: Int,
                       eta: Int, speed: Int, state: String) {
        guard #available(iOS 16.2, *) else { return }
        NavLiveActivityCore.shared.update(dir: dir, dist: dist, road: road,
                                          remainM: remainM, eta: eta, speed: speed, state: state)
    }
}
