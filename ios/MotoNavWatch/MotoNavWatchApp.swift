import SwiftUI

@main
struct MotoNavWatchApp: App {
    @StateObject private var model = WatchNaviModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .onAppear {
                    model.activate()
                    RuntimeKeeper.shared.start()
                }
        }
    }
}

/// 三种状态：导航中 / 已到达 / 待机。整屏黑底，只有箭头和距离会亮。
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
                              tpValid: model.tpAnyValid)
            case "arrive":
                ArrivedView()
            default:
                IdleView()
            }
        }
    }
}

private struct IdleView: View {
    @EnvironmentObject private var model: WatchNaviModel

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "location.north.line")
                .font(.system(size: 40, weight: .regular))
                .foregroundStyle(Color(white: 0.45))
            Text("MotoNav")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(Color(white: 0.85))
            Text("手机开始导航后显示")
                .font(.system(size: 12))
                .foregroundStyle(Color(white: 0.5))
                .multilineTextAlignment(.center)

            // 胎压：待机也能抬腕看一眼（手机轮询 30s 补发，导航中随帧带上）。
            if model.tpAnyValid {
                let low = model.tpFrontLow || model.tpRearLow
                Text("\(low ? "⚠ " : "")胎压 \(model.tpText) bar")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(low ? Color(red: 1.0, green: 0.36, blue: 0.31)
                                         : Color(red: 0.24, green: 0.86, blue: 0.52))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            Button {
                WatchNaviModel.shared.testHaptic()
            } label: {
                Text("测试震动")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(white: 0.75))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color(white: 0.14), in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
        }
        .padding(.horizontal, 12)
    }
}

private struct ArrivedView: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 52, weight: .regular))
                .foregroundStyle(Color(red: 0.29, green: 0.87, blue: 0.62))
            Text("已到达")
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        }
    }
}
