import SwiftUI

/// AirPods 风格连接底栏：微雪 1.75 寸 C 型鹅卵石 3D 圆盘 + 黑夜/白天自适应 + 状态 + 电量。
struct ConnectSheetView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var coord = ConnectAnimationCoordinator.shared
    @ObservedObject var ble = BleLink.shared

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(isDark ? 0.58 : 0.42)
                .ignoresSafeArea()
                .onTapGesture { /* 连接中不点空白关闭 */ }

            VStack(spacing: 0) {
                HStack {
                    Spacer(minLength: 36)
                    Text(coord.deviceTitle)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(isDark ? Color(red: 0.96, green: 0.97, blue: 0.99) : Color(white: 0.1))
                    Spacer(minLength: 0)
                    Button {
                        coord.dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(isDark ? Color.white.opacity(0.75) : Color(white: 0.35))
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(isDark ? Color.white.opacity(0.12) : Color(white: 0.92)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)

                // 0.16.2.250 Pro 抗锯齿：内部以 440×440（~1.7× SSAA）+ 4× MSAA 渲染后再平滑缩回 260×260，压制透明底圆盘外轮廓锯齿
                ConnectPuckSceneView(
                    spinning: coord.phase == .spinning,
                    spinSeconds: coord.spinSeconds,
                    isDark: isDark
                )
                .frame(width: 440, height: 440)
                .scaleEffect(260.0 / 440.0)
                .frame(width: 260, height: 260)
                .clipped()
                .padding(.top, 4)

                if coord.showBattery {
                    VStack(spacing: 4) {
                        HStack(spacing: 6) {
                            batteryGlyph
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(isDark ? Color.white.opacity(0.85) : Color(white: 0.15))
                        }
                        Text(batteryLabel)
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundColor(isDark ? Color(red: 0.96, green: 0.97, blue: 0.99) : Color(white: 0.1))
                    }
                    .padding(.top, 4)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                Text(connectStatusLabel)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(
                        coord.phase == .connected
                            ? (isDark ? Color(red: 0.20, green: 0.83, blue: 0.60) : Color(red: 0.12, green: 0.54, blue: 0.30))
                            : (isDark ? Color.white.opacity(0.72) : Color(white: 0.28))
                    )
                    .padding(.top, 8)

                HStack(spacing: 6) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 10))
                    Text(coord.footerHint)
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundColor(isDark ? Color.white.opacity(0.50) : Color(white: 0.55))
                .padding(.top, 4)
                .padding(.bottom, 22)
            }
            .frame(maxWidth: 390)
            .background(
                RoundedRectangle(cornerRadius: 38, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: isDark
                                ? [Color(red: 0.13, green: 0.14, blue: 0.17), Color(red: 0.09, green: 0.10, blue: 0.13)]
                                : [Color.white, Color(red: 0.965, green: 0.97, blue: 0.98)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 38, style: .continuous)
                            .stroke(isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(isDark ? 0.58 : 0.24), radius: 26, y: 12)
            )
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
        .animation(.easeOut(duration: 0.32), value: coord.showBattery)
        .animation(.easeOut(duration: 0.32), value: coord.phase)
        .animation(.easeInOut(duration: 0.25), value: isDark)
    }

    private var connectStatusLabel: String {
        switch coord.phase {
        case .connected: return "已连接圆屏"
        case .spinning, .idle: return "正在连接圆屏…"
        }
    }

    private var batteryLabel: String {
        if let p = ble.batteryPercent { return "\(p)%" }
        return "—"
    }

    private var batteryGlyph: some View {
        let pct = CGFloat(ble.batteryPercent ?? 100) / 100
        let strokeCol = isDark ? Color.white.opacity(0.82) : Color(white: 0.12)
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .stroke(strokeCol, lineWidth: 1.5)
                .frame(width: 28, height: 12)
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(Color(red: 0.19, green: 0.82, blue: 0.35))
                .frame(width: max(2, 22 * pct), height: 6)
                .padding(.leading, 3)
        }
        .overlay(alignment: .trailing) {
            Capsule().fill(strokeCol).frame(width: 2, height: 5)
                .offset(x: 4)
        }
    }
}
