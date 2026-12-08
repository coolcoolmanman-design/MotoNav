import WidgetKit
import SwiftUI
import ActivityKit

// 0.16.2.167：iPhone 灵动岛 + 锁屏 Live Activity 仪表盘重构版。
// Attributes 结构与主 app 的 LiveActivityBridge.swift 保持 100% 字段一致。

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

@main
struct MotoNavWidgetBundle: WidgetBundle {
    var body: some Widget {
        NavLiveActivityWidget()
    }
}

private enum LivePalette {
    static let bg = Color(red: 0.05, green: 0.06, blue: 0.08)
    static let card = Color(white: 0.12)
    static let orange = Color(red: 1.0, green: 0.40, blue: 0.12)
    static let amber = Color(red: 1.0, green: 0.66, blue: 0.16)
    static let coral = Color(red: 1.0, green: 0.28, blue: 0.18)
    static let green = Color(red: 0.16, green: 0.86, blue: 0.52)
    static let red = Color(red: 1.0, green: 0.24, blue: 0.22)
}

private func turnSymbol(_ dir: String) -> String {
    switch dir {
    case "L": return "arrow.turn.up.left"
    case "R": return "arrow.turn.up.right"
    case "SL": return "arrow.up.left"
    case "SR": return "arrow.up.right"
    case "U": return "arrow.uturn.left"
    case "A": return "flag.checkered"
    default: return "arrow.up"
    }
}

private func dirTitle(_ dir: String) -> String {
    switch dir {
    case "L": return "左转"
    case "R": return "右转"
    case "SL": return "左前方"
    case "SR": return "右前方"
    case "U": return "掉头"
    case "A": return "到达"
    default: return "直行"
    }
}

private func amountText(_ m: Int) -> String {
    if m < 0 { return "--" }
    return m >= 1000 ? String(format: "%.1f", Double(m) / 1000.0) : "\(max(10, (m / 10) * 10))"
}

private func unitText(_ m: Int) -> String {
    if m < 0 { return "" }
    return m >= 1000 ? "km" : "m"
}

private func compactDistText(_ m: Int) -> String {
    if m < 0 { return "--" }
    return "\(amountText(m))\(unitText(m))"
}

private func remainText(_ remainM: Int) -> String {
    guard remainM > 0 else { return "--" }
    return remainM >= 1000
        ? String(format: "%.1fkm", Double(remainM) / 1000.0)
        : "\(remainM)m"
}

private func approachProgress(_ dist: Int) -> CGFloat {
    guard dist >= 0 else { return 0.08 }
    if dist >= 500 { return 0.10 }
    return min(1.0, max(0.10, 1.0 - CGFloat(dist) / 500.0))
}

private func accentColor(_ s: NavActivityAttributes.ContentState) -> Color {
    if s.tpLow { return LivePalette.red }
    if s.dist >= 0 && s.dist <= 100 { return LivePalette.coral }
    return LivePalette.orange
}

private func hasValidTp(_ s: NavActivityAttributes.ContentState) -> Bool {
    !s.tp.isEmpty && s.tp != "--/--" && s.tp != "-- / --"
}

/// 发光橙色/红色转向图标块（锁屏与灵动岛展开共用）
private func turnTile(_ s: NavActivityAttributes.ContentState, size: CGFloat) -> some View {
    let tint = accentColor(s)
    return ZStack {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [tint.opacity(0.32), tint.opacity(0.12)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .stroke(tint.opacity(0.55), lineWidth: 1)
            )
        Image(systemName: turnSymbol(s.dir))
            .font(.system(size: size * 0.52, weight: .bold))
            .foregroundStyle(tint)
    }
    .frame(width: size, height: size)
}

/// 500m 临近转弯进度条
private func approachBar(_ s: NavActivityAttributes.ContentState) -> some View {
    let tint = accentColor(s)
    let p = approachProgress(s.dist)
    return GeometryReader { geo in
        ZStack(alignment: .leading) {
            Capsule().fill(Color(white: 0.18))
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [LivePalette.amber, tint],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: max(8, geo.size.width * p))
        }
    }
    .frame(height: 4)
}

/// 胎压状态胶囊（正常绿 / 低压红）
private func tpBadge(_ s: NavActivityAttributes.ContentState) -> some View {
    let tint = s.tpLow ? LivePalette.red : LivePalette.green
    let label = s.tpLow ? "⚠ \(s.tp)" : "\(s.tp) bar"
    return HStack(spacing: 4) {
        Image(systemName: "tirepressure")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(tint)
        Text(label)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(tint)
            .lineLimit(1)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 3.5)
    .background(tint.opacity(0.16), in: Capsule())
    .overlay(Capsule().stroke(tint.opacity(0.45), lineWidth: 0.8))
}

/// 锁屏仪表盘主卡片
private struct LockScreenCockpitView: View {
    let s: NavActivityAttributes.ContentState

    var body: some View {
        let tint = accentColor(s)
        VStack(alignment: .leading, spacing: 10) {
            // 顶行：发光转向块 + 距离/路名 + 独立车速胶囊
            HStack(alignment: .center, spacing: 12) {
                turnTile(s, size: 48)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(s.dir == "A" && s.dist == 0 ? "已到达" : amountText(s.dist))
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .contentTransition(.numericText())
                        if !(s.dir == "A" && s.dist == 0) {
                            Text(unitText(s.dist))
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color(white: 0.72))
                        }
                    }
                    Text(s.tpLow
                         ? "⚠ 胎压异常 · \(s.tp) bar"
                         : (s.road.isEmpty ? dirTitle(s.dir) : "\(dirTitle(s.dir)) · \(s.road)"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(s.tpLow ? LivePalette.red : Color(white: 0.76))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                // 独立车速胶囊
                VStack(spacing: -1) {
                    Text("\(max(0, s.speed))")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                    Text("km/h")
                        .font(.system(size: 9.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Color(white: 0.58))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(LivePalette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color(white: 0.22), lineWidth: 0.8)
                )
            }

            // 500m 倒计时条
            approachBar(s)

            // 底行：剩余里程 / 预计到达 / 红绿灯 + 胎压胶囊
            HStack(spacing: 8) {
                HStack(spacing: 10) {
                    metricChip(icon: "flag.checkered", text: remainText(s.remainM), color: .white)
                    if !s.eta.isEmpty {
                        metricChip(icon: "clock", text: s.eta, color: Color(white: 0.85))
                    }
                    if s.lights > 0 {
                        metricChip(icon: "trafficlight", text: "\(s.lights)", color: LivePalette.amber)
                    }
                }

                Spacer(minLength: 4)

                if hasValidTp(s) {
                    tpBadge(s)
                } else {
                    Text("MotoNav")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(tint.opacity(0.8))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(s.tpLow ? LivePalette.red.opacity(0.55) : Color.clear, lineWidth: 1.5)
                .padding(2)
        )
    }

    private func metricChip(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 3.5) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(color.opacity(0.85))
            Text(text)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(color)
                .lineLimit(1)
        }
    }
}

struct NavLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NavActivityAttributes.self) { ctx in
            LockScreenCockpitView(s: ctx.state)
                .activityBackgroundTint(LivePalette.bg)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(URL(string: "motonav://nav"))
        } dynamicIsland: { ctx in
            let s = ctx.state
            let tint = accentColor(s)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    turnTile(s, size: 42)
                        .padding(.leading, 2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(amountText(s.dist))
                                .font(.system(size: 24, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .contentTransition(.numericText())
                            Text(unitText(s.dist))
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color(white: 0.72))
                        }
                        if s.speed > 0 {
                            Text("\(s.speed) km/h")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(LivePalette.amber)
                        }
                    }
                    .padding(.trailing, 2)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(s.tpLow
                             ? "⚠ 胎压异常 · \(s.tp) bar"
                             : (s.road.isEmpty ? dirTitle(s.dir) : "\(dirTitle(s.dir)) · \(s.road)"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(s.tpLow ? LivePalette.red : Color(white: 0.88))
                            .lineLimit(1)

                        approachBar(s)

                        HStack(spacing: 8) {
                            Text(remainText(s.remainM))
                                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white)
                            if !s.eta.isEmpty {
                                Text("· \(s.eta)")
                                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(Color(white: 0.72))
                            }
                            if s.lights > 0 {
                                HStack(spacing: 2) {
                                    Image(systemName: "trafficlight")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(LivePalette.amber)
                                    Text("\(s.lights)")
                                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                        .foregroundStyle(LivePalette.amber)
                                }
                            }
                            Spacer(minLength: 4)
                            if hasValidTp(s) {
                                tpBadge(s)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: s.tpLow ? "exclamationmark.triangle.fill" : turnSymbol(s.dir))
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(tint)
            } compactTrailing: {
                Text(compactDistText(s.dist))
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(s.tpLow ? LivePalette.red : (s.dist >= 0 && s.dist <= 100 ? LivePalette.coral : .white))
                    .contentTransition(.numericText())
            } minimal: {
                Image(systemName: s.tpLow ? "exclamationmark.triangle.fill" : turnSymbol(s.dir))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(tint)
            }
            .widgetURL(URL(string: "motonav://nav"))
        }
    }
}
