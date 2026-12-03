import SwiftUI
import UIKit

/// 46mm 竖屏版面：上方转向箭头，中间到路口距离，底部当前路名。
struct NaviWatchView: View {
    let dir: String
    let dist: Int
    let road: String

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: TurnSymbol.name(dir))
                .font(.system(size: 86, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 100)
                .minimumScaleFactor(0.6)

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(Self.amount(dist))
                    .font(.system(size: 52, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
                Text(Self.unit(dist))
                    .font(.system(size: 18, weight: .medium, design: .rounded))
                    .foregroundStyle(Color(white: 0.62))
                    .lineLimit(1)
            }

            Text(road.isEmpty ? " " : road)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(white: 0.55))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .padding(.top, 2)
                .padding(.horizontal, 4)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }

    /// 1000 米以上换成公里，一位小数；以下取整到 10 米，避免数字抖。
    static func amount(_ m: Int) -> String {
        if m < 0 { return "--" }
        if m >= 1000 {
            let km = Double(m) / 1000.0
            return String(format: "%.1f", km)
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
