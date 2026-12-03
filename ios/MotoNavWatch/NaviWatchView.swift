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

    @State private var tick = 0
    private let timer = Timer.publish(every: 2.5, on: .main, in: .common).autoconnect()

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
        if angle != 0 { a.append("转弯 \(abs(angle))°") }
        return a.isEmpty ? ["导航中"] : a
    }

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: TurnSymbol.name(dir))
                .font(.system(size: 82, weight: .semibold))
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

            Text(infoItems[tick % infoItems.count])
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(Color(white: 0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 16)
                .onReceive(timer) { _ in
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
