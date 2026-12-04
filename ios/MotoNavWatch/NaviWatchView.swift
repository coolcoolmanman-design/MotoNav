import SwiftUI
import UIKit
import Combine

/// 46mm 竖屏版面：上方转向箭头，中间到路口距离 + 当前路名，底部一条轮播信息条。
/// 主视觉始终保持精简，剩余里程/预计到达/车速/红绿灯循环显示，抬腕一眼看重点。
struct NaviWatchView: View {
    let dir: String
    let dist: Int
    let road: String
    let angle: Int
    let remainM: Int
    let eta: Int
    let speed: Int
    let lights: Int
    /// 胎压：文本「2.3 / 2.5」、是否偏低、是否有可用读数
    let tpText: String
    let tpLow: Bool
    let tpValid: Bool

    @State private var tick = 0
    private let timer = Timer.publish(every: 2.5, on: .main, in: .common).autoconnect()

    /// 真实转角优先；angle==0（直行或缺失）按方向码给缺省角，保持原有方向感。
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
                ? String(format: "全程 %.1fkm", Double(remainM) / 1000.0)
                : "全程 \(remainM)m")
        }
        if eta > 0 { a.append(String(format: "%02d:%02d 到达", eta / 100, eta % 100)) }
        if speed > 0 { a.append("\(speed) km/h") }
        if lights > 0 { a.append("前方 \(lights) 个红绿灯") }
        if tpValid { a.append("胎压 \(tpText) bar") }
        if angle != 0 { a.append("转弯 \(abs(angle))°") }
        return a.isEmpty ? ["导航中"] : a
    }

    /// 胎压偏低时信息条不再轮播，钉住报警文案，避免骑手刚好错过那一帧。
    private var infoText: String {
        if tpLow { return "⚠ 胎压偏低 \(tpText) bar" }
        return infoItems[tick % max(1, infoItems.count)]
    }

    var body: some View {
        VStack(spacing: 0) {
            // 中成本 .159：箭头按真实转角连续旋转（angle 0=直行，正=右），缓弯急弯一眼可辨。
            // angle 缺失时退回方向码的缺省角度，保证左/右转仍有方向感。
            Group {
                if dir == "A" {
                    Image(systemName: "flag.checkered")
                        .font(.system(size: 72, weight: .semibold))
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 82, weight: .semibold))
                        .rotationEffect(.degrees(Double(rotationDeg)))
                        .animation(.easeInOut(duration: 0.5), value: angle)
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 96)
            .minimumScaleFactor(0.6)

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(Self.amount(dist))
                    .font(.system(size: 50, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
                Text(Self.unit(dist))
                    .font(.system(size: 17, weight: .medium, design: .rounded))
                    .foregroundStyle(Color(white: 0.62))
                    .lineLimit(1)
            }

            Text(road.isEmpty ? " " : road)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(white: 0.55))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .padding(.top, 2)
                .padding(.horizontal, 4)

            Spacer().frame(height: 6)

            Text(infoText)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(tpLow ? Color(red: 1.0, green: 0.36, blue: 0.31) : Color(white: 0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 16)
                .onReceive(timer) { _ in
                    guard !tpLow else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        tick = (tick + 1) % max(1, infoItems.count)
                    }
                }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }

    /// 1000 米以上换成公里，一位小数；以下取整到 10 米，避免数字抖。
    static func amount(_ m: Int) -> String {
        if m < 0 { return "--" }
        if m >= 1000 {
            return String(format: "%.1f", Double(m) / 1000.0)
        }
        return "\(max(10, (m / 10) * 10))"
    }

    static func unit(_ m: Int) -> String {
        if m < 0 { return "" }
        return m >= 1000 ? "km" : "米"
    }
}

/// 高德图标在手机上已收敛成 6 个方向 + 到达，这里映射到手表自带符号。
/// 符号名先做可用性检查，旧系统没有的符号退回直行箭头，避免整行空白。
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
