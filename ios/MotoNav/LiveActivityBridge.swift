import Foundation
import ActivityKit

// 中成本 .159：主 app 侧 Live Activity 生命周期管理。
// 只在导航中活跃：1Hz 节流更新；导航结束/到达立即 end。
// Attributes 字段与 MotoNavWidget/MotoNavWidget.swift 内定义保持一致。

/// 与手表推送共用一套数据；两个 target 各自独立定义，字段必须一致。
struct NavAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var dir: String
        var dist: Int
        var road: String
        var remainM: Int
        var eta: String
        var speed: Int
    }
}

@available(iOS 16.1, *)
private final class NavLiveActivityCore {
    static let shared = NavLiveActivityCore()
    private var activity: Activity<NavAttributes>?
    private var lastAt = Date.distantPast

    private func etaText(_ v: Int) -> String {
        v <= 0 ? "" : String(format: "%02d:%02d", v / 100, v % 100)
    }

    func update(dir: String, dist: Int, road: String, remainM: Int, eta: Int, speed: Int, state: String) {
        guard state == "nav" else { end(arrived: state == "arrive"); return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let st = NavAttributes.ContentState(dir: dir, dist: dist, road: road,
                                            remainM: remainM, eta: etaText(eta), speed: speed)
        if let a = activity {
            let now = Date()
            guard now.timeIntervalSince(lastAt) >= 1.0 else { return }
            lastAt = now
            Task { await a.update(ActivityContent(state: st, staleDate: nil)) }
        } else {
            do {
                activity = try Activity.request(attributes: NavAttributes(),
                                                content: ActivityContent(state: st, staleDate: nil))
            } catch {
                activity = nil
            }
        }
    }

    func end(arrived: Bool) {
        guard let a = activity else { return }
        activity = nil
        let st = NavAttributes.ContentState(dir: "A", dist: 0,
                                            road: arrived ? "已到达" : "导航结束",
                                            remainM: 0, eta: "", speed: 0)
        Task {
            await a.end(ActivityContent(state: st, staleDate: nil), dismissalPolicy: .immediate)
        }
    }
}

/// 顶层入口：调用方无需关心系统版本（主 app 部署目标 15.0）。
enum NavLiveActivityBridge {
    static func update(dir: String, dist: Int, road: String, remainM: Int,
                       eta: Int, speed: Int, state: String) {
        guard #available(iOS 16.1, *) else { return }
        NavLiveActivityCore.shared.update(dir: dir, dist: dist, road: road,
                                          remainM: remainM, eta: eta, speed: speed, state: state)
    }
}
