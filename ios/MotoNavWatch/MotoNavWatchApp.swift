import SwiftUI

@main
struct MotoNavWatchApp: App {
    @StateObject private var model = WatchNaviModel.shared
    @StateObject private var keeper = RuntimeKeeper.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(keeper)
                .onAppear {
                    model.activate()
                    keeper.start()
                }
        }
    }
}

/// 三种状态：导航中 / 已到达 / 待机。整屏黑底高对比。
struct RootView: View {
    @EnvironmentObject private var model: WatchNaviModel

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch model.state {
            case "nav":
                NaviWatchView(dir: model.dir, dist: model.dist, road: model.road,
                              angle: model.angle, remainM: model.remainM, eta: model.eta,
                              speed: model.speed, lights: model.lights,
                              tpText: model.tpText,
                              tpLow: model.tpFrontLow || model.tpRearLow,
                              tpValid: model.tpAnyValid,
                              tpFrontKpa: model.tpFrontKpa,
                              tpRearKpa: model.tpRearKpa,
                              tpFrontLow: model.tpFrontLow,
                              tpRearLow: model.tpRearLow,
                              tpFrontValid: model.tpFrontValid,
                              tpRearValid: model.tpRearValid,
                              tpAge: model.tpAge,
                              lcState: model.lcState,
                              lcSec: model.lcSec,
                              lcDist: model.lcDist)
            case "arrive":
                ArrivedView()
            default:
                IdleView()
            }
        }
    }
}

/// 04 待机页面（v2）：呼吸连接环 + 双轮独立胎压胶囊 + 左/右转盲操触感试震
private struct IdleView: View {
    @EnvironmentObject private var model: WatchNaviModel
    @State private var pulse = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            // 左上角橙色标识（右上角留空给 watchOS 系统时间）
            Image(systemName: "location.north.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(MotoPalette.orange)
                .rotationEffect(.degrees(45))
                .padding(.leading, 12)
                .padding(.top, 4)

            VStack(spacing: 6) {
                Spacer(minLength: 14)

                // 呼吸连接光环 + MotoNav
                ZStack {
                    Circle()
                        .stroke(MotoPalette.orange.opacity(pulse ? 0.45 : 0.14), lineWidth: 2)
                        .frame(width: 46, height: 46)
                        .scaleEffect(pulse ? 1.12 : 0.94)
                    Circle()
                        .fill(MotoPalette.orange.opacity(0.14))
                        .frame(width: 38, height: 38)
                    Image(systemName: "location.north.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(MotoPalette.orange)
                }

                VStack(spacing: 1) {
                    Text("MotoNav")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("手机开始导航后自动进入")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color(white: 0.54))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                // 前/后轮双胎压胶囊
                HStack(spacing: 6) {
                    tpPill(label: "前轮", kpa: model.tpFrontKpa, valid: model.tpFrontValid, low: model.tpFrontLow)
                    tpPill(label: "后轮", kpa: model.tpRearKpa, valid: model.tpRearValid, low: model.tpRearLow)
                }
                .padding(.horizontal, 8)
                .padding(.top, 2)

                // 左转 / 右转盲操震感试震按钮
                HStack(spacing: 6) {
                    hapticTestButton(title: "左转震感", icon: "arrow.turn.up.left") {
                        WatchNaviModel.shared.testHaptic(dir: "L")
                    }
                    hapticTestButton(title: "右转震感", icon: "arrow.turn.up.right") {
                        WatchNaviModel.shared.testHaptic(dir: "R")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 2)

                Spacer(minLength: 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }

    private func tpPill(label: String, kpa: Int, valid: Bool, low: Bool) -> some View {
        let tint: Color = !valid ? Color(white: 0.45) : (low ? MotoPalette.red : MotoPalette.green)
        let text = valid ? String(format: "%.1f", Double(kpa) / 100.0) : "--"
        return VStack(spacing: 1) {
            HStack(spacing: 3) {
                Circle().fill(tint).frame(width: 5, height: 5)
                Text(label)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Color(white: 0.62))
            }
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(text)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(valid ? (low ? MotoPalette.red : .white) : Color(white: 0.48))
                Text("bar")
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(Color(white: 0.52))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .background(
            (low ? MotoPalette.red.opacity(0.18) : Color(white: 0.11)),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(low ? MotoPalette.red.opacity(0.55) : Color(white: 0.20), lineWidth: 0.8)
        )
    }

    private func hapticTestButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(MotoPalette.orange)
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(white: 0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(Color(white: 0.14), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct ArrivedView: View {
    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(MotoPalette.green.opacity(0.18))
                    .frame(width: 68, height: 68)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 48, weight: .regular))
                    .foregroundStyle(MotoPalette.green)
            }
            Text("已到达目的地")
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
    }
}
