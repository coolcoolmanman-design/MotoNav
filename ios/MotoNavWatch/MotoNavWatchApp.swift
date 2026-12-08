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
                              tpValid: model.tpAnyValid,
                              tpFrontKpa: model.tpFrontKpa,
                              tpRearKpa: model.tpRearKpa,
                              tpFrontLow: model.tpFrontLow,
                              tpRearLow: model.tpRearLow,
                              tpFrontValid: model.tpFrontValid,
                              tpRearValid: model.tpRearValid,
                              tpAge: model.tpAge)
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

            // 胎压：首页常驻显示（无数据也显示 --，让人一眼知道这个功能在）。
            // 手机 App 一启动就开 30s 轮询推胎压；导航中随帧带上。
            let low = model.tpFrontLow || model.tpRearLow
            VStack(spacing: 2) {
                Text("胎压")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(Color(white: 0.42))
                Text("\(low ? "⚠ " : "")\(model.tpText) bar")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(low ? Color(red: 1.0, green: 0.36, blue: 0.31)
                                         : (model.tpAnyValid
                                            ? Color(red: 0.24, green: 0.86, blue: 0.52)
                                            : Color(white: 0.5)))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.top, 4)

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
