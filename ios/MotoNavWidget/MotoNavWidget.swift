import WidgetKit
import SwiftUI
import ActivityKit

// 中成本 .159：iPhone 锁屏 Live Activity（灵动岛 + 锁屏卡片）。
// UI 在独立的 MotoNavWidget 扩展 target 内；数据由主 app 经 ActivityKit 1Hz 推送。
// Attributes 结构与主 app 的 LiveActivityBridge.swift 保持字段一致（各自 target 内独立定义）。

struct NavActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var dir: String      // S/L/R/SL/SR/U/A
        var dist: Int        // 到路口距离（米）
        var road: String     // 当前路名
        var remainM: Int     // 全程剩余（米）
        var eta: String      // 预计到达 HH:mm
        var speed: Int       // 车速 km/h
        var tp: String       // 胎压「前/后」bar，-- 表示无读数
    }
}

@main
struct MotoNavWidgetBundle: WidgetBundle {
    var body: some Widget {
        NavLiveActivityWidget()
    }
}

private func turnSymbol(_ dir: String) -> String {
    switch dir {
    case "L": return "arrow.turn.up.left"
    case "R": return "arrow.turn.up.right"
    case "SL": return "arrow.up.left"
    case "SR": return "arrow.up.right"
    case "U": return "arrow.uturn.up"
    case "A": return "flag.checkered"
    default: return "arrow.up"
    }
}

private func amountText(_ m: Int) -> String {
    if m < 0 { return "--" }
    return m >= 1000 ? String(format: "%.1f", Double(m) / 1000.0) : "\(max(10, (m / 10) * 10))"
}

private func unitText(_ m: Int) -> String {
    if m < 0 { return "" }
    return m >= 1000 ? "km" : "米"
}

/// 箭头 + 距离 + 路名的主视觉，锁屏卡与灵动岛展开共用。
private func arrowHead(_ s: NavActivityAttributes.ContentState, size: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Image(systemName: turnSymbol(s.dir))
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.orange)
            Text(amountText(s.dist))
                .font(.system(size: size, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            Text(unitText(s.dist))
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(Color(white: 0.65))
        }
        Text(s.road.isEmpty ? " " : s.road)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color(white: 0.62))
            .lineLimit(1)
    }
}

private func bottomRow(_ s: NavActivityAttributes.ContentState) -> some View {
    var items: [String] = []
    if s.remainM > 0 {
        items.append(s.remainM >= 1000
            ? String(format: "全程 %.1fkm", Double(s.remainM) / 1000.0)
            : "全程 \(s.remainM)m")
    }
    if !s.eta.isEmpty { items.append("\(s.eta) 到达") }
    if s.speed > 0 { items.append("\(s.speed) km/h") }
    if !s.tp.isEmpty, s.tp != "--/--" { items.append("胎压 \(s.tp) bar") }
    return Text(items.joined(separator: " · "))
        .font(.system(size: 11, weight: .medium, design: .rounded))
        .foregroundStyle(Color(white: 0.72))
        .lineLimit(1)
}

struct NavLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NavActivityAttributes.self) { ctx in
            // 锁屏卡片；闭包参数是 ActivityViewContext，数据在 .state 里
            let s = ctx.state
            VStack(alignment: .leading, spacing: 6) {
                arrowHead(s, size: 30)
                bottomRow(s)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .activityBackgroundTint(Color(red: 0.06, green: 0.06, blue: 0.07))
            .widgetURL(URL(string: "motonav://nav"))
        } dynamicIsland: { ctx in
            let s = ctx.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: turnSymbol(s.dir))
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.orange)
                        .frame(width: 44)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(amountText(s.dist))
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                        Text(unitText(s.dist))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color(white: 0.65))
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.road.isEmpty ? " " : s.road)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color(white: 0.62))
                            .lineLimit(1)
                        bottomRow(s)
                    }
                }
            } compactLeading: {
                Image(systemName: turnSymbol(s.dir))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.orange)
            } compactTrailing: {
                Text("\(amountText(s.dist))\(s.dist >= 1000 ? "" : "m")")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            } minimal: {
                Image(systemName: turnSymbol(s.dir))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.orange)
            }
            .widgetURL(URL(string: "motonav://nav"))
        }
    }
}
