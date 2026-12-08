import SwiftUI
import UIKit
import Combine

/// MotoNav Watch 0.17：导航 / 胎压 / 骑行仪表三页。
/// 数据仍由 iPhone 经 WatchConnectivity 统一下发；Watch 只负责显示、动画与触觉反馈。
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
    @State private var infoTick = 0
    @State private var nearTurnPulse = false
    @State private var breathe = false
    private let timer = Timer.publish(every: 3.0, on: .main, in: .common).autoconnect()

    private var rotationDeg: Int {
        if angle != 0 { return angle }
        switch dir {
        case "L": return -90
        case "R": return 90
        case "SL": return -45
        case "SR": return 45
        case "U": return 180
        default: return 0
        }
    }

    private var infoItems: [String] {
        var a: [String] = []
        if remainM > 0 {
            a.append(remainM >= 1000
                     ? String(format: "全程 %.1f km", Double(remainM) / 1000.0)
                     : "全程 \(remainM)m")
        }
        if eta > 0 { a.append(String(format: "%02d:%02d 到达", eta / 100, eta % 100)) }
        if speed > 0 { a.append("\(speed) km/h") }
        if lights > 0 { a.append("前方 \(lights) 个红绿灯") }
        if tpValid { a.append("胎压 \(tpText) bar") }
        if angle != 0 { a.append("转弯 \(abs(angle))°") }
        return a.isEmpty ? ["导航中"] : a
    }

    private var infoText: String {
        if tpLow { return "⚠ 胎压异常 · \(tpText) bar" }
        return infoItems[infoTick % max(1, infoItems.count)]
    }

    var body: some View {
        TabView(selection: $page) {
            navigationPage
                .tag(0)
            pressurePage
                .tag(1)
            ridingPage
                .tag(2)
        }
        .tabViewStyle(.page(indexDisplayMode: .automatic))
        .background(Color.black)
        .onAppear {
            updateNearTurnPulse()
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { breathe = true }
        }
        .onChange(of: dist) { _, _ in updateNearTurnPulse() }
        .onReceive(timer) { _ in
            guard !tpLow else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                infoTick = (infoTick + 1) % max(1, infoItems.count)
            }
        }
    }

    // MARK: 01 导航页
    private var navigationPage: some View {
        VStack(spacing: 2) {
            HStack {
                Image(systemName: "location.north.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(MotoPalette.orange)
                Text("MOTONAV")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(Color(white: 0.55))
                Spacer()
                Text("导航")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color(white: 0.48))
            }
            .padding(.horizontal, 5)

            ZStack {
                Circle()
                    .stroke(Color(white: 0.13), lineWidth: 5)
                    .frame(width: 112, height: 112)
                Circle()
                    .trim(from: 0.08, to: dist >= 0 && dist <= 500 ? 0.82 : 0.64)
                    .stroke(MotoPalette.orange.opacity(0.72), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .frame(width: 112, height: 112)
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.35), value: dist <= 500)
                Image(systemName: dir == "A" ? "flag.checkered" : "arrow.up")
                    .font(.system(size: 58, weight: .bold))
                    .foregroundStyle(MotoPalette.orange)
                    .rotationEffect(.degrees(Double(rotationDeg)))
                    .scaleEffect(nearTurnPulse ? (breathe ? 1.04 : 0.98) : 1.0)
                    .animation(.easeInOut(duration: 0.45), value: rotationDeg)
            }
            .frame(height: 116)

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(Self.amount(dist))
                    .font(.system(size: 43, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                Text(Self.unit(dist))
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(white: 0.62))
            }
            .animation(.easeOut(duration: 0.25), value: dist)

            Text(road.isEmpty ? "等待道路信息" : road)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(white: 0.78))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 5)

            Rectangle().fill(Color(white: 0.18)).frame(height: 1).padding(.horizontal, 8).padding(.top, 5)

            Text(infoText)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(tpLow ? MotoPalette.red : Color(white: 0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.68)
                .contentTransition(.opacity)
                .frame(height: 17)
                .padding(.top, 2)

            HStack(spacing: 4) {
                Image(systemName: "flag.checkered")
                    .foregroundStyle(MotoPalette.orange)
                Text(remainText)
                    .foregroundStyle(.white)
                Spacer(minLength: 3)
                Image(systemName: "clock")
                    .foregroundStyle(Color(white: 0.58))
                Text(etaText)
                    .foregroundStyle(.white)
            }
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .padding(.horizontal, 7)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
    }

    // MARK: 02 胎压页
    private var pressurePage: some View {
        VStack(spacing: 7) {
            HStack {
                Image(systemName: "tirepressure")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(MotoPalette.orange)
                Text("胎压监控")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Circle()
                    .fill(tpAnyFresh ? MotoPalette.green : Color(white: 0.38))
                    .frame(width: 6, height: 6)
                    .scaleEffect(tpAnyFresh && breathe ? 1.25 : 0.85)
                    .animation(.easeInOut(duration: 0.9), value: breathe)
                Text(tpAnyFresh ? "数据有效" : "无有效数据")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Color(white: 0.58))
            }
            .padding(.horizontal, 5)

            HStack(spacing: 8) {
                PressureGauge(title: "前轮", kpa: tpFrontKpa, valid: tpFrontValid,
                              low: tpFrontLow)
                PressureGauge(title: "后轮", kpa: tpRearKpa, valid: tpRearValid,
                              low: tpRearLow)
            }
            .frame(maxWidth: .infinity)

            if tpLow {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(MotoPalette.red)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(tpFrontLow && tpRearLow ? "前后轮胎压偏低" : (tpFrontLow ? "前轮胎压偏低" : "后轮胎压偏低"))
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                        Text("请安全停车后检查轮胎")
                            .font(.system(size: 9))
                            .foregroundStyle(Color(white: 0.68))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(MotoPalette.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(MotoPalette.red.opacity(0.45), lineWidth: 1))
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
            } else {
                Text(tpStatusText)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Color(white: 0.52))
                    .lineLimit(1)
            }

            Text(tpAgeText)
                .font(.system(size: 8, design: .rounded))
                .foregroundStyle(Color(white: 0.40))
            Text("环形刻度 0–4.0 bar · 低压阈值沿用手机设置")
                .font(.system(size: 7, weight: .regular))
                .foregroundStyle(Color(white: 0.34))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 7)
        .animation(.easeInOut(duration: 0.3), value: tpLow)
    }

    // MARK: 03 骑行仪表页
    private var ridingPage: some View {
        VStack(spacing: 5) {
            HStack {
                Image(systemName: "speedometer")
                    .foregroundStyle(MotoPalette.orange)
                Text("骑行仪表")
                    .foregroundStyle(.white)
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Text("LIVE")
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .tracking(1)
                    .foregroundStyle(MotoPalette.orange)
            }
            .padding(.horizontal, 5)

            ZStack {
                Circle()
                    .trim(from: 0.12, to: 0.88)
                    .stroke(Color(white: 0.16), style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(90))
                Circle()
                    .trim(from: 0.12, to: 0.12 + 0.76 * speedProgress)
                    .stroke(MotoPalette.orange, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(90))
                    .shadow(color: MotoPalette.orange.opacity(0.35), radius: 5)
                    .animation(.easeInOut(duration: 0.35), value: speed)
                VStack(spacing: 0) {
                    Text("\(max(0, speed))")
                        .font(.system(size: 42, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                    Text("km/h")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Color(white: 0.62))
                }
                .animation(.easeOut(duration: 0.25), value: speed)
            }
            .frame(width: 132, height: 132)
            .padding(.top, 1)

            HStack(spacing: 0) {
                metricCell(title: "剩余里程", value: remainText)
                metricDivider
                metricCell(title: "预计到达", value: etaText)
                metricDivider
                metricCell(title: "红绿灯", value: lights > 0 ? "\(lights)" : "--")
            }
            .padding(.horizontal, 1)

            HStack(spacing: 4) {
                Image(systemName: "tirepressure")
                    .foregroundStyle(tpLow ? MotoPalette.red : MotoPalette.green)
                Text(tpValid ? "\(tpText) bar" : "胎压 -- / --")
                    .foregroundStyle(tpLow ? MotoPalette.red : Color(white: 0.78))
                    .contentTransition(.numericText())
            }
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background((tpLow ? MotoPalette.red : MotoPalette.green).opacity(0.10), in: Capsule())
            .animation(.easeInOut(duration: 0.25), value: tpText)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
    }

    private var metricDivider: some View {
        Rectangle().fill(Color(white: 0.22)).frame(width: 1, height: 29)
    }

    private func metricCell(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .contentTransition(.numericText())
            Text(title)
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(Color(white: 0.52))
        }
        .frame(maxWidth: .infinity)
    }

    private var speedProgress: CGFloat {
        min(max(CGFloat(speed) / 160.0, 0.025), 1.0)
    }

    private var tpAnyFresh: Bool { tpFrontValid || tpRearValid }
    private var tpStatusText: String {
        if !tpAnyFresh { return "暂无有效胎压数据" }
        if tpFrontValid && tpRearValid { return "前后轮数据正常接收" }
        return tpFrontValid ? "后轮数据暂不可用" : "前轮数据暂不可用"
    }
    private var tpAgeText: String {
        guard tpAge >= 0 else { return "尚未收到传感器数据" }
        return tpAge < 300 ? "数据更新于 \(tpAge) 秒前" : "数据已超过 5 分钟，已标记过期"
    }
    private var remainText: String {
        guard remainM > 0 else { return "--" }
        return remainM >= 1000 ? String(format: "%.1f km", Double(remainM) / 1000.0) : "\(remainM) m"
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
        return m >= 1000 ? "km" : "米"
    }
}

private struct PressureGauge: View {
    let title: String
    let kpa: Int
    let valid: Bool
    let low: Bool

    private var barValue: Double { valid ? Double(kpa) / 100.0 : 0 }
    /// 仪表视觉刻度为 0–4.0 bar；这只是显示刻度，不代表车型安全范围。
    private var progress: CGFloat { min(max(CGFloat(barValue / 4.0), 0), 1) }
    private var tint: Color {
        guard valid else { return Color(white: 0.35) }
        return low ? MotoPalette.red : MotoPalette.green
    }

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                Circle()
                    .stroke(Color(white: 0.16), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                Circle()
                    .trim(from: 0, to: 0.78 * progress)
                    .stroke(tint, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-129))
                    .shadow(color: tint.opacity(valid ? 0.28 : 0), radius: 4)
                    .animation(.easeInOut(duration: 0.35), value: kpa)
                    .animation(.easeInOut(duration: 0.25), value: low)
                VStack(spacing: 0) {
                    Text(valid ? String(format: "%.1f", barValue) : "--")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .foregroundStyle(valid ? .white : Color(white: 0.48))
                        .contentTransition(.numericText())
                    Text("bar")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(Color(white: 0.58))
                }
                .animation(.easeOut(duration: 0.25), value: kpa)
            }
            .frame(width: 88, height: 88)

            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(white: 0.76))
            Text(!valid ? "无有效数据" : (low ? "低压" : "数据有效"))
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity)
    }
}

private enum MotoPalette {
    static let orange = Color(red: 1.0, green: 0.35, blue: 0.12)
    static let green = Color(red: 0.12, green: 0.84, blue: 0.52)
    static let red = Color(red: 1.0, green: 0.22, blue: 0.20)
}

/// 高德方向码映射保留，供 Complication 或其他界面复用。
enum TurnSymbol {
    static func name(_ dir: String) -> String {
        let want: String
        switch dir {
        case "L": want = "arrow.turn.up.left"
        case "R": want = "arrow.turn.up.right"
        case "SL": want = "arrow.up.left"
        case "SR": want = "arrow.up.right"
        case "U": want = "arrow.uturn.up"
        case "A": want = "flag.checkered"
        default: want = "arrow.up"
        }
        if UIImage(systemName: want) != nil { return want }
        return "arrow.up"
    }
}
