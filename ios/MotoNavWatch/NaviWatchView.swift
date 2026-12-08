import SwiftUI
import UIKit

/// MotoNav Watch 0.16.2.166：严格对齐设计稿的三页分页界面（导航 / 胎压 / 骑行仪表）
/// - 左上角仅放橙色功能图标，右上角完全留白给 watchOS 系统时钟（绝不重叠）
/// - GeometryReader 自适应 41mm–49mm 表盘，底部预留分页圆点安全区（绝不裁切或重叠）
struct NaviWatchView: View {
    let dir: String
    let dist: Int
    let road: String
    let angle: Int
    let remainM: Int
    let eta: Int
    let speed: Int
    let lights: Int
    let tpText: String
    let tpLow: Bool
    let tpValid: Bool
    let tpFrontKpa: Int
    let tpRearKpa: Int
    let tpFrontLow: Bool
    let tpRearLow: Bool
    let tpFrontValid: Bool
    let tpRearValid: Bool
    let tpAge: Int

    @State private var page = 0
    @State private var nearTurnPulse = false
    @State private var breathe = false

    private var dirTitle: String {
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

    private var roadLineText: String {
        if tpLow { return "⚠ 胎压异常 · \(tpText) bar" }
        if road.isEmpty { return dirTitle }
        return "\(dirTitle) · \(road)"
    }

    var body: some View {
        TabView(selection: $page) {
            navigationPage.tag(0)
            pressurePage.tag(1)
            ridingPage.tag(2)
        }
        .tabViewStyle(.page(indexDisplayMode: .automatic))
        .background(Color.black.ignoresSafeArea())
        .onAppear {
            updateNearTurnPulse()
            withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                breathe = true
            }
        }
        .onChange(of: dist) { _, _ in updateNearTurnPulse() }
    }

    // MARK: - 01 导航页面（左转/右转大箭头 + 橙色微光 + 距离 + 方向·路名 + 里程|到达）
    private var navigationPage: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let arrowSize = min(geo.size.width * 0.30, h * 0.27)
            let distSize = min(38, h * 0.19)

            ZStack(alignment: .topLeading) {
                // 温暖橙色径向背光（对齐效果图氛围）
                RadialGradient(
                    colors: [
                        MotoPalette.orange.opacity(nearTurnPulse ? 0.34 : 0.22),
                        MotoPalette.orange.opacity(0.06),
                        .clear
                    ],
                    center: UnitPoint(x: 0.5, y: 0.36),
                    startRadius: 6,
                    endRadius: geo.size.width * 0.58
                )
                .ignoresSafeArea()

                // 左上角橙色导航图标（右上角完全留空给 watchOS 系统时间）
                Image(systemName: "location.north.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(MotoPalette.orange)
                    .rotationEffect(.degrees(45))
                    .padding(.leading, 10)
                    .padding(.top, 2)

                VStack(spacing: 0) {
                    Spacer(minLength: 14)

                    // 大号弯曲转向箭头 + 柔和橙色光晕
                    ZStack {
                        Circle()
                            .trim(from: 0.08, to: dist >= 0 && dist <= 500 ? 0.86 : 0.62)
                            .stroke(
                                LinearGradient(
                                    colors: [MotoPalette.orange.opacity(0.85), MotoPalette.orange.opacity(0.15)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                            )
                            .frame(width: arrowSize * 1.48, height: arrowSize * 1.48)
                            .rotationEffect(.degrees(-135))
                            .animation(.easeInOut(duration: 0.35), value: dist <= 500)

                        Image(systemName: TurnSymbol.name(dir))
                            .font(.system(size: arrowSize, weight: .heavy))
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [Color(red: 1.0, green: 0.56, blue: 0.22), MotoPalette.orange],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .shadow(color: MotoPalette.orange.opacity(0.45), radius: 8, y: 2)
                            .scaleEffect(nearTurnPulse ? (breathe ? 1.06 : 0.96) : 1.0)
                            .animation(.easeInOut(duration: 0.35), value: dir)
                    }
                    .frame(height: arrowSize * 1.52)

                    // 距离数值 + 单位
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(Self.amount(dist))
                            .font(.system(size: distSize, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .contentTransition(.numericText())
                        Text(Self.unit(dist))
                            .font(.system(size: distSize * 0.48, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color(white: 0.82))
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .animation(.easeOut(duration: 0.22), value: dist)

                    // 方向 · 道路名称（胎压低时红字告警）
                    Text(roadLineText)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(tpLow ? MotoPalette.red : Color(white: 0.90))
                        .lineLimit(1)
                        .minimumScaleFactor(0.68)
                        .padding(.horizontal, 8)
                        .padding(.top, 2)

                    // 细分隔线
                    Rectangle()
                        .fill(Color(white: 0.22))
                        .frame(height: 1)
                        .padding(.horizontal, 12)
                        .padding(.top, 6)

                    // 底部两栏：剩余里程 | 预计到达（严格留出底部分页点安全区）
                    HStack(spacing: 6) {
                        HStack(spacing: 3) {
                            Image(systemName: "flag.checkered")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color(white: 0.85))
                            Text(remainText)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        Rectangle()
                            .fill(Color(white: 0.28))
                            .frame(width: 1, height: 11)
                        HStack(spacing: 3) {
                            Image(systemName: "clock")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color(white: 0.72))
                            Text(etaText)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    }
                    .padding(.top, 5)
                    .padding(.bottom, 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - 02 胎压监控页面（双开环表盘 + 绿/红状态胶囊 + 低压异常红卡）
    private var pressurePage: some View {
        GeometryReader { geo in
            let gaugeSize = min(geo.size.width * 0.42, geo.size.height * 0.40)

            ZStack(alignment: .topLeading) {
                // 左上角橙色胎压图标（右上角留空给 watchOS 系统时间）
                Image(systemName: "tirepressure")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(MotoPalette.orange)
                    .padding(.leading, 10)
                    .padding(.top, 2)

                VStack(spacing: 4) {
                    Spacer(minLength: 18)

                    HStack(spacing: 8) {
                        PressureGauge(
                            title: "前轮",
                            kpa: tpFrontKpa,
                            valid: tpFrontValid,
                            low: tpFrontLow,
                            size: gaugeSize
                        )
                        PressureGauge(
                            title: "后轮",
                            kpa: tpRearKpa,
                            valid: tpRearValid,
                            low: tpRearLow,
                            size: gaugeSize
                        )
                    }
                    .padding(.horizontal, 6)

                    if tpLow {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(MotoPalette.red)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(tpFrontLow && tpRearLow ? "前后轮胎压异常" : (tpFrontLow ? "前轮胎压异常" : "后轮胎压异常"))
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.white)
                                Text("请安全停车检查")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(Color(white: 0.78))
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(MotoPalette.red.opacity(0.20), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(MotoPalette.red.opacity(0.50), lineWidth: 1)
                        )
                        .padding(.horizontal, 6)
                        .padding(.top, 2)
                    } else {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(tpAnyFresh ? MotoPalette.green : Color(white: 0.38))
                                .frame(width: 6, height: 6)
                                .scaleEffect(tpAnyFresh && breathe ? 1.25 : 0.85)
                            Text(tpStatusLine)
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .foregroundStyle(Color(white: 0.64))
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(white: 0.11), in: Capsule())
                        .padding(.top, 2)
                    }

                    Spacer(minLength: 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - 03 骑行仪表页面（顶部半圆发光速度弧 + 三列数据 + 底部胎压绿/红胶囊）
    private var ridingPage: some View {
        GeometryReader { geo in
            let dialW = min(geo.size.width * 0.74, geo.size.height * 0.62)

            ZStack(alignment: .topLeading) {
                // 左上角橙色仪表图标（右上角留空给 watchOS 系统时间）
                Image(systemName: "speedometer")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(MotoPalette.orange)
                    .padding(.leading, 10)
                    .padding(.top, 2)

                VStack(spacing: 0) {
                    Spacer(minLength: 14)

                    // 发光橙色半圆弧速度表
                    ZStack {
                        // 底轨（220° 开口向下）
                        Circle()
                            .trim(from: 0.0, to: 0.62)
                            .stroke(Color(white: 0.17), style: StrokeStyle(lineWidth: 9, lineCap: .round))
                            .rotationEffect(.degrees(158))
                        // 发光进度弧
                        Circle()
                            .trim(from: 0.0, to: 0.62 * speedProgress)
                            .stroke(
                                LinearGradient(
                                    colors: [Color(red: 1.0, green: 0.62, blue: 0.18), MotoPalette.orange],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ),
                                style: StrokeStyle(lineWidth: 9, lineCap: .round)
                            )
                            .rotationEffect(.degrees(158))
                            .shadow(color: MotoPalette.orange.opacity(0.50), radius: 6)
                            .animation(.easeInOut(duration: 0.30), value: speed)

                        VStack(spacing: -2) {
                            Text("\(max(0, speed))")
                                .font(.system(size: min(40, dialW * 0.34), weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .contentTransition(.numericText())
                            Text("km/h")
                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                .foregroundStyle(Color(white: 0.66))
                        }
                        .offset(y: 4)
                        .animation(.easeOut(duration: 0.22), value: speed)
                    }
                    .frame(width: dialW, height: dialW * 0.72)

                    // 三列核心指标：里程 | 预计到达 | 红绿灯
                    HStack(spacing: 0) {
                        metricCell(title: "里程", value: remainShortText)
                        metricDivider
                        metricCell(title: "预计到达", value: etaText)
                        metricDivider
                        VStack(spacing: 1) {
                            HStack(spacing: 3) {
                                Image(systemName: "trafficlight")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(MotoPalette.orange)
                                Text(lights > 0 ? "\(lights)" : "--")
                                    .font(.system(size: 13, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .contentTransition(.numericText())
                            }
                            Text("红绿灯")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(Color(white: 0.56))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 2)

                    // 底部胎压胶囊
                    HStack(spacing: 5) {
                        Image(systemName: "tirepressure")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(tpLow ? MotoPalette.red : MotoPalette.green)
                        Text(tpValid ? "\(tpText) bar" : "-- / -- bar")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(tpLow ? MotoPalette.red : MotoPalette.green)
                            .contentTransition(.numericText())
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        (tpLow ? MotoPalette.red : MotoPalette.green).opacity(0.14),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .stroke((tpLow ? MotoPalette.red : MotoPalette.green).opacity(0.45), lineWidth: 1)
                    )
                    .padding(.top, 7)
                    .padding(.bottom, 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var metricDivider: some View {
        Rectangle().fill(Color(white: 0.22)).frame(width: 1, height: 24)
    }

    private func metricCell(title: String, value: String) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.68)
                .contentTransition(.numericText())
            Text(title)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Color(white: 0.56))
        }
        .frame(maxWidth: .infinity)
    }

    private var speedProgress: CGFloat {
        min(max(CGFloat(speed) / 140.0, 0.04), 1.0)
    }

    private var tpAnyFresh: Bool { tpFrontValid || tpRearValid }

    private var tpStatusLine: String {
        if !tpAnyFresh { return "等待胎压传感器数据" }
        let ageStr = tpAge >= 0 && tpAge < 300 ? "\(tpAge)秒前" : "已过期"
        return "胎压正常 · \(ageStr)"
    }

    private var remainText: String {
        guard remainM > 0 else { return "--" }
        return remainM >= 1000 ? String(format: "%.1f km", Double(remainM) / 1000.0) : "\(remainM) m"
    }

    private var remainShortText: String {
        guard remainM > 0 else { return "--" }
        return remainM >= 1000 ? String(format: "%.1fkm", Double(remainM) / 1000.0) : "\(remainM)m"
    }

    private var etaText: String {
        eta > 0 ? String(format: "%02d:%02d", eta / 100, eta % 100) : "--:--"
    }

    private func updateNearTurnPulse() {
        let shouldPulse = dist >= 0 && dist <= 180
        guard shouldPulse != nearTurnPulse else { return }
        nearTurnPulse = shouldPulse
    }

    /// 1000 米以上换成公里，一位小数；以下取整到 10 米，避免数字抖。
    static func amount(_ m: Int) -> String {
        if m < 0 { return "--" }
        if m >= 1000 { return String(format: "%.1f", Double(m) / 1000.0) }
        return "\(max(10, (m / 10) * 10))"
    }

    static func unit(_ m: Int) -> String {
        if m < 0 { return "" }
        return m >= 1000 ? "km" : "m"
    }
}

private struct PressureGauge: View {
    let title: String
    let kpa: Int
    let valid: Bool
    let low: Bool
    let size: CGFloat

    private var barValue: Double { valid ? Double(kpa) / 100.0 : 0 }
    private var progress: CGFloat { min(max(CGFloat(barValue / 4.0), 0.04), 1.0) }
    private var tint: Color {
        guard valid else { return Color(white: 0.36) }
        return low ? MotoPalette.red : MotoPalette.green
    }
    private var badgeText: String {
        if !valid { return "--" }
        return low ? "低压" : "正常"
    }

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                // 240° 开口向下圆弧底轨
                Circle()
                    .trim(from: 0.0, to: 0.68)
                    .stroke(Color(white: 0.16), style: StrokeStyle(lineWidth: 6.5, lineCap: .round))
                    .rotationEffect(.degrees(148))
                // 发光色弧
                Circle()
                    .trim(from: 0.0, to: valid ? 0.68 * progress : 0.0)
                    .stroke(tint, style: StrokeStyle(lineWidth: 6.5, lineCap: .round))
                    .rotationEffect(.degrees(148))
                    .shadow(color: tint.opacity(valid ? 0.42 : 0), radius: 5)
                    .animation(.easeInOut(duration: 0.35), value: kpa)
                    .animation(.easeInOut(duration: 0.25), value: low)

                VStack(spacing: -1) {
                    Text(valid ? String(format: "%.1f", barValue) : "--")
                        .font(.system(size: min(22, size * 0.30), weight: .bold, design: .rounded))
                        .foregroundStyle(valid ? .white : Color(white: 0.48))
                        .contentTransition(.numericText())
                    Text("bar")
                        .font(.system(size: 9, weight: .medium, design: .rounded))
                        .foregroundStyle(Color(white: 0.65))
                }
                .offset(y: -1)
            }
            .frame(width: size, height: size * 0.86)

            // 实心状态胶囊（绿色「正常」/ 红色「低压」）
            Text(badgeText)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(valid ? (low ? .white : .black) : Color(white: 0.6))
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
                .background(valid ? tint : Color(white: 0.18), in: Capsule())

            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color(white: 0.80))
        }
        .frame(maxWidth: .infinity)
    }
}

private enum MotoPalette {
    static let orange = Color(red: 1.0, green: 0.38, blue: 0.10)
    static let green = Color(red: 0.15, green: 0.86, blue: 0.52)
    static let red = Color(red: 1.0, green: 0.23, blue: 0.20)
}

/// 高德方向码映射：优先使用真实弯曲转向图标，不再只用直线箭头旋转。
enum TurnSymbol {
    static func name(_ dir: String) -> String {
        let want: String
        switch dir {
        case "L": want = "arrow.turn.up.left"
        case "R": want = "arrow.turn.up.right"
        case "SL": want = "arrow.up.left"
        case "SR": want = "arrow.up.right"
        case "U": want = "arrow.uturn.left"
        case "A": want = "flag.checkered"
        default: want = "arrow.up"
        }
        if UIImage(systemName: want) != nil { return want }
        return "arrow.up"
    }
}
