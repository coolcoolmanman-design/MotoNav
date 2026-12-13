import SwiftUI
import UIKit

/// MotoNav Watch v2（0.16.2.167）：
/// - 01 导航页：贴边 500m 发光倒计时环 + 弯曲大箭头 + 距离 + 方向路名 + 车速/里程/ETA 三栏
/// - 02 胎压页：双开环仪表 + 低压红边全屏告警框 + 传感器新鲜度
/// - 03 骑行仪表：多段渐变速度弧 + 三张磨砂数据卡 + 底部胎压胶囊
/// - 支持表冠（Digital Crown）丝滑切页 + 常亮熄屏（AOD）低功耗降亮视图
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
    let lcState: Int
    let lcSec: Int
    let lcDist: Int

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var page = 0
    @State private var crownPage: Double = 0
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

    /// 500m 倒计时环进度（500m→0.05，0m→1.0）
    private var approachProgress: CGFloat {
        guard dist >= 0 else { return 0.0 }
        if dist >= 500 { return 0.08 }
        return min(1.0, max(0.08, 1.0 - CGFloat(dist) / 500.0))
    }

    private var approachColor: Color {
        if tpLow { return MotoPalette.red }
        if dist >= 0 && dist <= 100 { return MotoPalette.coral }
        return MotoPalette.orange
    }

    var body: some View {
        Group {
            if isLuminanceReduced {
                aodNavigationView
            } else {
                TabView(selection: $page) {
                    navigationPage.tag(0)
                    pressurePage.tag(1)
                    ridingPage.tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .automatic))
                .focusable(true)
                .digitalCrownRotation(
                    $crownPage,
                    from: 0,
                    through: 2,
                    by: 1,
                    sensitivity: .low,
                    isContinuous: false,
                    isHapticFeedbackEnabled: true
                )
                .onChange(of: crownPage) { _, newVal in
                    let idx = min(2, max(0, Int(newVal.rounded())))
                    if idx != page {
                        withAnimation(.easeInOut(duration: 0.22)) { page = idx }
                    }
                }
                .onChange(of: page) { _, newPage in
                    let target = Double(newPage)
                    if abs(crownPage - target) > 0.4 { crownPage = target }
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .onAppear {
            updateNearTurnPulse()
            withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                breathe = true
            }
        }
        .onChange(of: dist) { _, _ in updateNearTurnPulse() }
    }

    // MARK: - 05 常亮熄屏（AOD）低功耗防烧屏视图
    private var aodNavigationView: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let arrowSize = min(geo.size.width * 0.28, h * 0.25)
            let distSize = min(36, h * 0.18)

            VStack(spacing: 4) {
                Spacer(minLength: 18)

                Image(systemName: TurnSymbol.name(dir))
                    .font(.system(size: arrowSize, weight: .semibold))
                    .foregroundStyle(MotoPalette.orange.opacity(0.68))

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(Self.amount(dist))
                        .font(.system(size: distSize, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(white: 0.78))
                    Text(Self.unit(dist))
                        .font(.system(size: distSize * 0.46, weight: .medium, design: .rounded))
                        .foregroundStyle(Color(white: 0.55))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.75)

                Text(roadLineText)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tpLow ? MotoPalette.red.opacity(0.8) : Color(white: 0.56))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 10)

                Spacer(minLength: 8)

                HStack(spacing: 10) {
                    Text(speed > 0 ? "\(speed) km/h" : "-- km/h")
                    Text("·")
                    Text(remainShortText)
                    Text("·")
                    Text(etaText)
                }
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(Color(white: 0.42))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.bottom, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - 01 导航页面（贴边 500m 倒计时环 + 弯曲大箭头 + 车速/里程/ETA）
    private var navigationPage: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let arrowSize = min(geo.size.width * 0.30, h * 0.26)
            let distSize = min(38, h * 0.19)

            ZStack(alignment: .topLeading) {
                // 温暖橙色径向背光
                RadialGradient(
                    colors: [
                        approachColor.opacity(nearTurnPulse ? 0.32 : 0.18),
                        approachColor.opacity(0.05),
                        .clear
                    ],
                    center: UnitPoint(x: 0.5, y: 0.35),
                    startRadius: 6,
                    endRadius: geo.size.width * 0.58
                )
                .ignoresSafeArea()

                // 贴边 500m 倒计时发光进度环
                RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .stroke(Color(white: 0.14), lineWidth: 2.5)
                    .padding(2)
                    .ignoresSafeArea()

                RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .trim(from: 0, to: approachProgress)
                    .stroke(
                        LinearGradient(
                            colors: [MotoPalette.amber, approachColor],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        style: StrokeStyle(lineWidth: 3.0, lineCap: .round)
                    )
                    .padding(2)
                    .shadow(color: approachColor.opacity(0.55), radius: 4)
                    .ignoresSafeArea()
                    .animation(.easeOut(duration: 0.35), value: approachProgress)

                // 左上角橙色导航图标（右上角完全留空给 watchOS 系统时钟）
                Image(systemName: "location.north.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(approachColor)
                    .rotationEffect(.degrees(45))
                    .padding(.leading, 12)
                    .padding(.top, 4)

                VStack(spacing: 0) {
                    Spacer(minLength: 14)

                    // 大号弯曲转向箭头 + 柔光环
                    ZStack {
                        Circle()
                            .stroke(approachColor.opacity(0.18), lineWidth: 2)
                            .frame(width: arrowSize * 1.46, height: arrowSize * 1.46)

                        Image(systemName: TurnSymbol.name(dir))
                            .font(.system(size: arrowSize, weight: .heavy))
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [Color(red: 1.0, green: 0.62, blue: 0.24), approachColor],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .shadow(color: approachColor.opacity(0.52), radius: 10, y: 2)
                            .scaleEffect(nearTurnPulse ? (breathe ? 1.07 : 0.96) : 1.0)
                            .animation(.easeInOut(duration: 0.32), value: dir)
                    }
                    .frame(height: arrowSize * 1.46)

                    // 距离数值 + 单位
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(Self.amount(dist))
                            .font(.system(size: distSize, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .contentTransition(.numericText())
                        Text(Self.unit(dist))
                            .font(.system(size: distSize * 0.46, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color(white: 0.80))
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
                        .padding(.horizontal, 10)
                        .padding(.top, 1)

                    // 腾讯红绿灯读秒（无数据时不占位）：红/绿圆点 + 剩余秒 + 到路口距离
                    if lcState == 0 || lcState == 1 {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(lcState == 1 ? MotoPalette.green : MotoPalette.red)
                                .frame(width: 8, height: 8)
                                .shadow(color: (lcState == 1 ? MotoPalette.green : MotoPalette.red).opacity(0.6), radius: 3)
                            Text(lcState == 1 ? "绿 \(max(0, lcSec))s" : "红 \(max(0, lcSec))s")
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .foregroundStyle(lcState == 1 ? MotoPalette.green : MotoPalette.red)
                                .contentTransition(.numericText())
                            if lcDist >= 0 {
                                Text("\(lcDist)m")
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(Color(white: 0.70))
                            }
                        }
                        .padding(.top, 2)
                    }

                    // 细分隔线
                    Rectangle()
                        .fill(Color(white: 0.20))
                        .frame(height: 1)
                        .padding(.horizontal, 14)
                        .padding(.top, 5)

                    // 底部三栏：车速 | 剩余里程 | ETA（留足底部分页圆点安全区）
                    HStack(spacing: 4) {
                        HStack(spacing: 2) {
                            Text("\(max(0, speed))")
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .foregroundStyle(MotoPalette.amber)
                                .contentTransition(.numericText())
                            Text("km/h")
                                .font(.system(size: 8.5, weight: .medium, design: .rounded))
                                .foregroundStyle(Color(white: 0.62))
                        }
                        .frame(maxWidth: .infinity)

                        Rectangle().fill(Color(white: 0.26)).frame(width: 1, height: 11)

                        Text(remainShortText)
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                            .frame(maxWidth: .infinity)

                        Rectangle().fill(Color(white: 0.26)).frame(width: 1, height: 11)

                        Text(etaText)
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color(white: 0.86))
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 5)
                    .padding(.bottom, 15)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - 02 胎压监控页面（双开环表盘 + 低压红边呼吸警报）
    private var pressurePage: some View {
        GeometryReader { geo in
            let gaugeSize = min(geo.size.width * 0.42, geo.size.height * 0.40)

            ZStack(alignment: .topLeading) {
                // 低压全屏红边呼吸警示框
                if tpLow {
                    RoundedRectangle(cornerRadius: 34, style: .continuous)
                        .stroke(MotoPalette.red.opacity(breathe ? 0.85 : 0.30), lineWidth: 3)
                        .padding(2)
                        .ignoresSafeArea()
                }

                // 左上角胎压图标（右上角留空给系统时间）
                Image(systemName: "tirepressure")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(tpLow ? MotoPalette.red : MotoPalette.orange)
                    .padding(.leading, 12)
                    .padding(.top, 4)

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
                                .font(.system(size: 14, weight: .bold))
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
                        .background(MotoPalette.red.opacity(0.22), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(MotoPalette.red.opacity(0.55), lineWidth: 1)
                        )
                        .padding(.horizontal, 8)
                        .padding(.top, 2)
                    } else {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(tpAnyFresh ? MotoPalette.green : Color(white: 0.38))
                                .frame(width: 6, height: 6)
                                .scaleEffect(tpAnyFresh && breathe ? 1.25 : 0.85)
                            Text(tpStatusLine)
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .foregroundStyle(Color(white: 0.68))
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(white: 0.11), in: Capsule())
                        .padding(.top, 2)
                    }

                    Spacer(minLength: 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - 03 骑行仪表页面（多段渐变速度弧 + 三张磨砂卡 + 胎压胶囊）
    private var ridingPage: some View {
        GeometryReader { geo in
            let dialW = min(geo.size.width * 0.72, geo.size.height * 0.60)

            ZStack(alignment: .topLeading) {
                Image(systemName: "speedometer")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(MotoPalette.orange)
                    .padding(.leading, 12)
                    .padding(.top, 4)

                VStack(spacing: 0) {
                    Spacer(minLength: 14)

                    // 多段渐变速度弧（绿→琥珀→橙→红）
                    ZStack {
                        Circle()
                            .trim(from: 0.0, to: 0.62)
                            .stroke(Color(white: 0.16), style: StrokeStyle(lineWidth: 9, lineCap: .round))
                            .rotationEffect(.degrees(158))

                        Circle()
                            .trim(from: 0.0, to: 0.62 * speedProgress)
                            .stroke(
                                AngularGradient(
                                    gradient: Gradient(colors: [
                                        MotoPalette.green,
                                        MotoPalette.amber,
                                        MotoPalette.orange,
                                        MotoPalette.red
                                    ]),
                                    center: .center,
                                    startAngle: .degrees(0),
                                    endAngle: .degrees(225)
                                ),
                                style: StrokeStyle(lineWidth: 9, lineCap: .round)
                            )
                            .rotationEffect(.degrees(158))
                            .shadow(color: speedTint.opacity(0.50), radius: 6)
                            .animation(.easeInOut(duration: 0.28), value: speed)

                        VStack(spacing: -2) {
                            Text("\(max(0, speed))")
                                .font(.system(size: min(40, dialW * 0.34), weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .contentTransition(.numericText())
                            Text("km/h")
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .foregroundStyle(Color(white: 0.64))
                        }
                        .offset(y: 4)
                        .animation(.easeOut(duration: 0.22), value: speed)
                    }
                    .frame(width: dialW, height: dialW * 0.70)

                    // 三张微磨砂指标卡：里程 / ETA / 红绿灯
                    HStack(spacing: 4) {
                        glassMetricCard(title: "里程", value: remainShortText, accent: .white)
                        glassMetricCard(title: "到达", value: etaText, accent: .white)
                        glassMetricCard(title: "红绿灯", value: lights > 0 ? "\(lights)" : "--", accent: MotoPalette.amber)
                    }
                    .padding(.horizontal, 8)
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
                    .padding(.vertical, 4.5)
                    .background(
                        (tpLow ? MotoPalette.red : MotoPalette.green).opacity(0.14),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .stroke((tpLow ? MotoPalette.red : MotoPalette.green).opacity(0.45), lineWidth: 1)
                    )
                    .padding(.top, 6)
                    .padding(.bottom, 15)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func glassMetricCard(title: String, value: String, accent: Color) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.68)
                .contentTransition(.numericText())
            Text(title)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(Color(white: 0.56))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color(white: 0.20), lineWidth: 0.6)
        )
    }

    private var speedProgress: CGFloat {
        min(max(CGFloat(speed) / 140.0, 0.04), 1.0)
    }

    private var speedTint: Color {
        if speed >= 100 { return MotoPalette.red }
        if speed >= 65 { return MotoPalette.orange }
        if speed >= 35 { return MotoPalette.amber }
        return MotoPalette.green
    }

    private var tpAnyFresh: Bool { tpFrontValid || tpRearValid }

    private var tpStatusLine: String {
        if !tpAnyFresh { return "等待胎压传感器数据" }
        let ageStr = tpAge >= 0 && tpAge < 300 ? "\(tpAge)秒前" : "已过期"
        return "胎压正常 · \(ageStr)"
    }

    private var remainShortText: String {
        guard remainM > 0 else { return "--" }
        return remainM >= 1000 ? String(format: "%.1fkm", Double(remainM) / 1000.0) : "\(remainM)m"
    }

    private var etaText: String {
        eta > 0 ? String(format: "%02d:%02d", eta / 100, eta % 100) : "--:--"
    }

    private func updateNearTurnPulse() {
        let shouldPulse = dist >= 0 && dist <= 150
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
                Circle()
                    .trim(from: 0.0, to: 0.68)
                    .stroke(Color(white: 0.16), style: StrokeStyle(lineWidth: 6.5, lineCap: .round))
                    .rotationEffect(.degrees(148))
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

enum MotoPalette {
    static let orange = Color(red: 1.0, green: 0.38, blue: 0.10)
    static let amber = Color(red: 1.0, green: 0.68, blue: 0.16)
    static let coral = Color(red: 1.0, green: 0.29, blue: 0.18)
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
