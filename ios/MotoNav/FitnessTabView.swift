import SwiftUI
import MapKit
import UIKit

// MARK: - 独立底部「健身」Tab 主页（对齐预览稿：本周骑行目标环 + 三端就绪胶囊 + 双入口 + 最近骑行）

struct FitnessTabView: View {
    let wide: Bool
    let onStartRouteCycling: () -> Void

    @ObservedObject private var session = CyclingSession.shared
    @ObservedObject private var recorder = RideRecorder.shared
    @ObservedObject private var ble = BleLink.shared
    @ObservedObject private var watch = WatchNavBridge.shared
    @State private var showSettings = false

    private var cyclingRides: [RideRecorder.Ride] {
        recorder.rides.filter { $0.isFitnessCycling }
    }

    private var weekStats: (km: Double, sec: Double, ascent: Double, kcal: Double) {
        let cal = Calendar.current
        let weekAgo = cal.date(byAdding: .day, value: -7, to: Date()) ?? Date.distantPast
        let list = cyclingRides.filter { $0.started >= weekAgo }
        let km = list.reduce(0.0) { $0 + $1.meters / 1000.0 }
        let sec = list.reduce(0.0) { $0 + ($1.movingSec ?? ($1.ended?.timeIntervalSince($1.started) ?? 0)) }
        let asc = list.reduce(0.0) { $0 + ($1.ascentM ?? 0) }
        let kc = list.reduce(0.0) { $0 + ($1.kcal ?? 0) }
        return (km, sec, asc, kc)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 顶部标题栏
            HStack {
                Text("健身")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .foregroundColor(AppTheme.text)
                Spacer()
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(AppTheme.sub)
                        .frame(width: 40, height: 40)
                        .background(AppTheme.card, in: Circle())
                }
                .buttonStyle(.plain)
            }

            if wide {
                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 14) {
                        weeklyHeroCard
                        deviceReadinessRow
                        actionButtons
                    }
                    .frame(maxWidth: .infinity)
                    recentRidesSection
                        .frame(maxWidth: .infinity)
                }
            } else {
                weeklyHeroCard
                deviceReadinessRow
                actionButtons
                recentRidesSection
            }
        }
        .onAppear {
            WatchNavBridge.shared.refreshStatus()
        }
        .sheet(isPresented: $showSettings) {
            FitnessSettingsSheet()
        }
    }

    // MARK: - 本周骑行目标环卡

    private var weeklyHeroCard: some View {
        let stats = weekStats
        let goal = max(10.0, session.profile.weeklyGoalKm)
        let progress = min(1.0, stats.km / goal)

        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("本周骑行")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(AppTheme.sub)

                heroStatRow(icon: "clock", label: "总时长", value: CyclingFormat.durationHM(stats.sec))
                heroStatRow(icon: "arrow.up.right", label: "累计爬升", value: "+\(Int(stats.ascent.rounded())) m")
                heroStatRow(icon: "flame.fill", label: "动态热量", value: "\(Int(stats.kcal.rounded())) kcal")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ZStack {
                Circle()
                    .stroke(AppTheme.sunken, lineWidth: 11)
                Circle()
                    .trim(from: 0, to: max(0.03, progress))
                    .stroke(
                        AngularGradient(
                            colors: [Color(red: 0.16, green: 0.88, blue: 0.56), Color(red: 0.48, green: 0.96, blue: 0.42)],
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: 11, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .shadow(color: AppTheme.green.opacity(0.35), radius: 6)

                VStack(spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(String(format: "%.1f", stats.km))
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .foregroundColor(AppTheme.text)
                            .minimumScaleFactor(0.7)
                            .lineLimit(1)
                        Text("km")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(AppTheme.sub)
                    }
                    Text("/ \(Int(goal)) km")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundColor(AppTheme.sub)
                }
            }
            .frame(width: 116, height: 116)
        }
        .padding(18)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(AppTheme.stroke.opacity(0.28), lineWidth: 0.8)
        )
    }

    private func heroStatRow(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(AppTheme.sub)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(AppTheme.sub)
                Text(value)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundColor(AppTheme.text)
            }
        }
    }

    // MARK: - 三端就绪状态胶囊栏

    private var deviceReadinessRow: some View {
        let watchReady = session.watchHrFresh || watch.watchReachable || watch.isRecentlySeen
        let watchDot: Color = watchReady ? AppTheme.green : (watch.watchInstalled ? AppTheme.chartCyan : (watch.watchPaired ? .orange : AppTheme.sub))
        let watchText: String = {
            if session.watchHrFresh && session.liveHr > 0 { return "Watch ♥ \(session.liveHr)" }
            if watch.watchReachable || watch.isRecentlySeen { return "Watch 已连" }
            if watch.watchInstalled { return "Watch 已装" }
            if watch.watchPaired { return "Watch 未伴侣装" }
            return "Watch 未连"
        }()
        let screenText: String = {
            if !ble.isReady { return "圆屏未连" }
            if let pct = ble.screenBattery { return "圆屏 \(pct)%" }
            return "圆屏已连"
        }()

        return HStack(spacing: 8) {
            readinessPill(dot: watchDot, icon: "applewatch", text: watchText)
            readinessPill(dot: ble.isReady ? AppTheme.green : AppTheme.sub, icon: "circle.circle.fill", text: screenText)
            readinessPill(dot: AppTheme.chartCyan, icon: "barometer", text: session.barometerAvailable ? "GPS·气压计" : "GPS 就绪")
        }
    }

    private func readinessPill(dot: Color, icon: String, text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(dot).frame(width: 6, height: 6)
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(AppTheme.sub)
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(AppTheme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .padding(.horizontal, 8)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppTheme.stroke.opacity(0.25), lineWidth: 0.7)
        )
    }

    // MARK: - 双主入口按钮

    private var actionButtons: some View {
        VStack(spacing: 10) {
            Button {
                session.start(mode: .free)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "figure.outdoor.cycle")
                        .font(.system(size: 18, weight: .bold))
                    Text(session.isActive ? "回到实时骑行码表" : "开始自由骑行")
                        .font(.system(size: 17, weight: .bold))
                }
                .foregroundColor(.black)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.24, green: 0.90, blue: 0.56), Color(red: 0.34, green: 0.86, blue: 0.48)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    in: Capsule()
                )
                .shadow(color: AppTheme.green.opacity(0.32), radius: 10, y: 4)
            }
            .buttonStyle(.plain)

            Button {
                onStartRouteCycling()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                        .font(.system(size: 15, weight: .semibold))
                    Text("选路线骑行")
                        .font(.system(size: 15.5, weight: .semibold))
                }
                .foregroundColor(AppTheme.text)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(AppTheme.card, in: Capsule())
                .overlay(
                    Capsule().stroke(AppTheme.stroke.opacity(0.35), lineWidth: 0.9)
                )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 最近骑行列表

    private var recentRidesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("最近骑行")
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(AppTheme.text)
                .padding(.top, 4)

            if cyclingRides.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bicycle")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundColor(AppTheme.green.opacity(0.8))
                    Text("还没有健身骑行记录")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(AppTheme.text)
                    Text("戴上 Apple Watch 或直接点击「开始自由骑行」，结束时可查看曲线并手动勾选写入 Apple 健身。")
                        .font(.system(size: 12))
                        .foregroundColor(AppTheme.sub)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
                .padding(.horizontal, 16)
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            } else {
                ForEach(cyclingRides.prefix(10)) { ride in
                    NavigationLink(destination: CyclingDetailView(ride: ride)) {
                        CyclingHistoryCard(ride: ride)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - 骑行历史卡片（含迷你轨迹缩略图）

private struct CyclingHistoryCard: View {
    let ride: RideRecorder.Ride

    var body: some View {
        let km = ride.meters / 1000.0
        let sec = max(1, ride.movingSec ?? (ride.ended?.timeIntervalSince(ride.started) ?? 1))
        let avgKmh = (ride.meters / sec) * 3.6
        let title = "\(CyclingFormat.daySlotTitle(ride.started)) · \(String(format: "%.1f", km)) km"
        let hrPart = (ride.avgHr ?? 0) > 0 ? " · ♥ \(ride.avgHr!)" : ""
        let ascPart = (ride.ascentM ?? 0) > 0 ? " · +\(Int((ride.ascentM ?? 0).rounded())) m" : ""

        HStack(spacing: 12) {
            MiniTrackThumbnail(fixes: ride.fixes)
                .frame(width: 56, height: 56)
                .background(Color(red: 0.08, green: 0.11, blue: 0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundColor(AppTheme.text)
                    .lineLimit(1)
                Text("均速 \(String(format: "%.1f", avgKmh)) km/h\(hrPart)\(ascPart)")
                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    .foregroundColor(AppTheme.sub)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(AppTheme.sub.opacity(0.6))
        }
        .padding(12)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.stroke.opacity(0.24), lineWidth: 0.7)
        )
    }
}

// MARK: - 实时全屏大码表屏（对齐预览稿左屏：Z1-Z5 彩条 + 超大时速 + 2×3 指标格 + 地图切换 + 长按结束）

struct CyclingLiveView: View {
    @ObservedObject private var session = CyclingSession.shared
    @ObservedObject private var watch = WatchNavBridge.shared
    @ObservedObject private var guide = WebMotorSession.shared
    @State private var showMap = false
    @State private var mapFollow = true
    @State private var mapOverview = false
    @State private var mapFollowResumeWork: DispatchWorkItem?
    @State private var endHoldProgress: CGFloat = 0
    @State private var holdingEnd = false
    @State private var holdTimer: Timer?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topStatusStrip
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                if showMap {
                    liveMapBody
                } else {
                    liveTelemetryBody
                }

                Spacer(minLength: 8)
                bottomControlBar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
            }

            if let toast = session.lapToastText {
                VStack {
                    Text(toast)
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .foregroundColor(.black)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color(red: 0.72, green: 1.0, blue: 0.17), in: Capsule())
                        .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
                        .padding(.top, 56)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .animation(.spring(response: 0.3), value: session.lapToastText)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { WatchNavBridge.shared.refreshStatus() }
        .sheet(isPresented: Binding(
            get: { session.pendingFinishRide != nil },
            set: { if !$0 && session.pendingFinishRide != nil { session.cancelFinish() } }
        )) {
            if let ride = session.pendingFinishRide {
                CyclingFinishSheet(ride: ride)
            }
        }
    }

    private var topStatusStrip: some View {
        HStack {
            HStack(spacing: 6) {
                Circle()
                    .fill(session.isPaused ? Color.orange : Color(red: 0.19, green: 0.85, blue: 0.45))
                    .frame(width: 8, height: 8)
                Text(session.isSimulated ? "模拟路线骑行中" : (session.autoPaused ? "自动暂停中" : (session.manualPaused ? "已手动暂停" : (session.profile.autoPauseEnabled ? "骑行中 · 自动暂停开" : "骑行中"))))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(Color(white: 0.85))
            }

            Spacer()

            let watchOnline = session.watchHrFresh || watch.watchReachable || watch.isRecentlySeen
            let watchLabel: String = {
                if session.watchHrFresh && session.liveHr > 0 { return "Watch ♥ \(session.liveHr)" }
                if watchOnline { return "Watch 已连" }
                if watch.watchInstalled { return "Watch 待唤醒" }
                if watch.watchPaired { return "Watch 未伴侣装" }
                return "Watch 未连"
            }()
            HStack(spacing: 5) {
                Image(systemName: "applewatch")
                    .font(.system(size: 11, weight: .bold))
                Text(watchLabel)
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundColor(watchOnline ? Color(red: 0.25, green: 0.92, blue: 0.56) : (watch.watchPaired && !watch.watchInstalled ? Color.orange : Color(white: 0.6)))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background((watchOnline ? Color.green.opacity(0.18) : (watch.watchPaired && !watch.watchInstalled ? Color.orange.opacity(0.18) : Color(white: 0.14))), in: Capsule())

            Button {
                session.showLiveScreen = false
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(Color(white: 0.7))
                    .frame(width: 30, height: 30)
                    .background(Color(white: 0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 4)
        }
    }

    private var liveTelemetryBody: some View {
        VStack(spacing: 14) {
            // 5 段心率区间彩条
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    ForEach(CyclingHRZone.allCases, id: \.rawValue) { z in
                        let active = session.watchHrFresh && session.liveHr > 0 && session.hrZone == z
                        Text(z.shortName)
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundColor(active ? .black : .white.opacity(0.65))
                            .frame(maxWidth: .infinity)
                            .frame(height: active ? 30 : 24)
                            .background(z.color.opacity(active ? 1.0 : 0.32), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .animation(.easeInOut(duration: 0.2), value: session.hrZone)
                    }
                }
                Text(session.watchHrFresh && session.liveHr > 0
                     ? "\(session.hrZone.shortName) \(session.hrZone.label)区间"
                     : "佩戴 Apple Watch 实时显示心率区间")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(session.watchHrFresh && session.liveHr > 0 ? .black : Color(white: 0.65))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                    .background(
                        (session.watchHrFresh && session.liveHr > 0 ? session.hrZone.color : Color(white: 0.16)),
                        in: Capsule()
                    )
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)

            // 超大时速 + 均速对比箭
            VStack(spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(String(format: "%.1f", session.speedKmh))
                        .font(.system(size: 76, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(session.isPaused ? Color(white: 0.55) : .white)
                    Text("km/h")
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                        .foregroundColor(Color(white: 0.65))
                }

                let faster = session.speedKmh >= session.avgSpeedKmh
                HStack(spacing: 5) {
                    Text(faster ? "▲" : "▼")
                        .font(.system(size: 11, weight: .bold))
                    Text("均 \(String(format: "%.1f", session.avgSpeedKmh))")
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                .foregroundColor(faster ? Color(red: 0.24, green: 0.90, blue: 0.50) : Color.orange)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background((faster ? Color.green.opacity(0.16) : Color.orange.opacity(0.16)), in: Capsule())
            }
            .padding(.vertical, 4)

            // 2×3 高对比度玻璃数据格
            let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
            LazyVGrid(columns: cols, spacing: 10) {
                metricTile(
                    value: session.watchHrFresh && session.liveHr > 0 ? "\(session.liveHr)" : "--",
                    unit: "bpm",
                    label: "实时心率",
                    icon: "heart.fill",
                    accent: session.watchHrFresh && session.liveHr > 0 ? session.hrZone.color : Color(white: 0.55),
                    tintBg: session.watchHrFresh && session.liveHr > 0 ? session.hrZone.color.opacity(0.14) : Color(white: 0.11)
                )
                metricTile(
                    value: String(format: "%+.1f%%", session.gradePct),
                    unit: "",
                    label: "实时坡度",
                    icon: nil,
                    accent: session.gradePct >= 3.0 ? Color.orange : (session.gradePct <= -2.0 ? AppTheme.chartCyan : .white),
                    tintBg: session.gradePct >= 3.0 ? Color.orange.opacity(0.14) : Color(white: 0.11)
                )
                metricTile(
                    value: String(format: "%.2f", session.distanceM / 1000.0),
                    unit: "km",
                    label: "本次里程",
                    icon: nil,
                    accent: .white,
                    tintBg: Color(white: 0.11)
                )
                metricTile(
                    value: CyclingFormat.durationHMS(session.movingSec),
                    unit: "",
                    label: "移动时长",
                    icon: nil,
                    accent: .white,
                    tintBg: Color(white: 0.11)
                )
                metricTile(
                    value: "+\(Int(session.ascentM.rounded()))",
                    unit: "m",
                    label: "累计爬升",
                    icon: nil,
                    accent: .white,
                    tintBg: Color(white: 0.11)
                )
                metricTile(
                    value: session.liveCadence > 0 ? "\(session.liveCadence)" : "\(session.displayPowerW)",
                    unit: session.liveCadence > 0 ? "rpm" : "W",
                    label: session.liveCadence > 0
                        ? "踏频 · \(session.displayPowerW)W · \(Int(session.kcal.rounded())) kcal"
                        : "\(session.hasRealPower ? "实测功率" : "估算功率") · \(Int(session.kcal.rounded())) kcal",
                    icon: nil,
                    accent: .white,
                    tintBg: Color(white: 0.11)
                )
            }
            .padding(.horizontal, 16)
        }
    }

    private func metricTile(value: String, unit: String, label: String, icon: String?, accent: Color, tintBg: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(accent)
                }
                Text(value)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundColor(accent.opacity(0.8))
                }
            }
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(Color(white: 0.62))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .background(tintBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(accent.opacity(tintBg == Color(white: 0.11) ? 0.12 : 0.35), lineWidth: 0.9)
        )
    }

    private var liveMapBody: some View {
        let planned = session.activePlannedRouteCoords
        let routeKey = guide.route?.id.uuidString ?? ""
        let activeHeading = (guide.running && guide.fitnessCyclingActive) ? guide.headingDegrees : session.headingDegrees
        return ZStack(alignment: .top) {
            CyclingTrackMapView(
                fixes: session.liveFixes,
                followUser: mapFollow && !mapOverview,
                overview: mapOverview,
                heading: activeHeading,
                routeCoords: planned,
                routeKey: routeKey,
                riderPosition: session.liveRouteCoordinate,
                hideSystemBlueDot: session.isSimulated || session.liveRouteCoordinate != nil,
                onUserCameraChange: {
                    guard !mapOverview else { return }
                    mapFollow = false
                    mapFollowResumeWork?.cancel()
                    let work = DispatchWorkItem { mapFollow = true }
                    mapFollowResumeWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 7.0, execute: work)
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 14)
            .padding(.top, 12)

            VStack(spacing: 8) {
                HStack(spacing: 14) {
                    Text("\(String(format: "%.1f", session.speedKmh)) km/h")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.white)
                    if session.watchHrFresh && session.liveHr > 0 {
                        Text("♥ \(session.liveHr)")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(session.hrZone.color)
                    }
                    Text(String(format: "%+.1f%%", session.gradePct))
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.orange)
                    Text("\(String(format: "%.2f", session.distanceM / 1000.0)) km")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(Color(white: 0.85))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(.ultraThinMaterial, in: Capsule())

                if guide.running && guide.fitnessCyclingActive && !guide.instruction.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: turnArrowIcon(guide.turnDirection))
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(AppTheme.chartCyan)
                        Text(NaviBridge.distText(guide.turnMetres))
                            .font(.system(size: 15, weight: .heavy, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(.white)
                        Text(guide.instruction)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Color(white: 0.86))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.76), in: Capsule())
                    .overlay(Capsule().stroke(AppTheme.chartCyan.opacity(0.45), lineWidth: 0.8))
                }

                Spacer()

                // 右下角视角切换控制条：第一人称 3D 跟车 ↔ 看全程
                HStack {
                    Spacer()
                    if !mapFollow && !mapOverview {
                        Button {
                            mapFollowResumeWork?.cancel()
                            mapFollow = true
                        } label: {
                            Label("回到 3D 跟车", systemImage: "location.north.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(AppTheme.green, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        mapFollowResumeWork?.cancel()
                        mapOverview.toggle()
                        if !mapOverview { mapFollow = true }
                    } label: {
                        Label(mapOverview ? "3D 第一人称" : "看全程", systemImage: mapOverview ? "location.north.line.fill" : "map")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.black.opacity(0.76), in: Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.bottom, 14)
            }
            .padding(.top, 24)
            .padding(.horizontal, 22)
        }
        .frame(maxHeight: .infinity)
        .onDisappear {
            mapFollowResumeWork?.cancel()
            mapFollowResumeWork = nil
        }
    }

    private func turnArrowIcon(_ dir: String) -> String {
        switch dir {
        case "L": return "arrow.turn.up.left"
        case "R": return "arrow.turn.up.right"
        case "SL": return "arrow.up.left"
        case "SR": return "arrow.up.right"
        case "U": return "arrow.uturn.down"
        default: return "arrow.up"
        }
    }

    private var bottomControlBar: some View {
        HStack(spacing: 10) {
            circleCtrlButton(title: "计圈", subtitle: "LAP \(session.currentLapNumber)", bg: Color(white: 0.16), fg: .white) {
                session.recordLap()
            }
            circleCtrlButton(title: showMap ? "码表" : "地图", subtitle: nil, bg: Color(white: 0.16), fg: .white) {
                withAnimation(.easeInOut(duration: 0.2)) { showMap.toggle() }
                session.setRoundCyclingPage(showMap ? 2 : 0)
            }
            circleCtrlButton(
                title: session.isPaused ? "继续" : "暂停",
                subtitle: nil,
                bg: session.isPaused ? Color.green.opacity(0.26) : Color.orange.opacity(0.24),
                fg: session.isPaused ? Color(red: 0.30, green: 0.95, blue: 0.56) : Color.orange
            ) {
                session.toggleManualPause()
            }

            // 长按 0.7 秒结束（防误触）
            ZStack {
                Capsule()
                    .fill(Color(red: 0.92, green: 0.24, blue: 0.22))
                GeometryReader { geo in
                    Capsule()
                        .fill(Color.white.opacity(0.32))
                        .frame(width: geo.size.width * endHoldProgress)
                }
                .clipShape(Capsule())
                Text(holdingEnd ? "松手前保持..." : "长按结束")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in startHoldEndIfNeeded() }
                    .onEnded { _ in cancelHoldEnd() }
            )
        }
    }

    private func circleCtrlButton(title: String, subtitle: String?, bg: Color, fg: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(fg)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundColor(fg.opacity(0.65))
                }
            }
            .frame(width: 58, height: 56)
            .background(bg, in: Circle())
        }
        .buttonStyle(.plain)
    }

    private func startHoldEndIfNeeded() {
        guard !holdingEnd else { return }
        holdingEnd = true
        endHoldProgress = 0
        holdTimer?.invalidate()
        let start = Date()
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { timer in
            let p = min(1.0, Date().timeIntervalSince(start) / 0.70)
            endHoldProgress = CGFloat(p)
            if p >= 1.0 {
                timer.invalidate()
                holdTimer = nil
                holdingEnd = false
                endHoldProgress = 0
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                session.requestFinish()
            }
        }
    }

    private func cancelHoldEnd() {
        holdTimer?.invalidate()
        holdTimer = nil
        holdingEnd = false
        withAnimation(.easeOut(duration: 0.15)) { endHoldProgress = 0 }
    }
}

// MARK: - 结束骑行复盘与保存弹窗（含手动勾选「写入 Apple 健身」+ GPX 导出）

struct CyclingFinishSheet: View {
    let ride: RideRecorder.Ride
    @ObservedObject private var session = CyclingSession.shared
    @State private var saveToHealth = false           // 按用户要求：默认不自动写入，在结束弹窗手动勾选
    @State private var saving = false
    @State private var healthAlertMsg: String? = nil
    @State private var shareURL: URL? = nil
    @State private var confirmDiscard = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    // 轨迹地图（心率/速度着色）
                    CyclingTrackMapView(fixes: ride.fixes, followUser: false)
                        .frame(height: 190)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                    // 速度 / 心率 / 海拔多轴曲线图
                    CyclingMultiChartView(fixes: ride.fixes)
                        .frame(height: 120)
                        .padding(12)
                        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    // 核心汇总条
                    let km = ride.meters / 1000.0
                    let sec = max(1, ride.movingSec ?? (ride.ended?.timeIntervalSince(ride.started) ?? 1))
                    let avgKmh = (ride.meters / sec) * 3.6
                    let hrTxt = (ride.avgHr ?? 0) > 0 ? " · 均心率 \(ride.avgHr!)" : ""
                    Text("\(String(format: "%.2f", km)) km · \(CyclingFormat.durationHMS(sec)) · 均速 \(String(format: "%.1f", avgKmh))\(hrTxt) · +\(Int((ride.ascentM ?? 0).rounded()))m")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundColor(AppTheme.sub)
                        .multilineTextAlignment(.center)

                    // 手动勾选写入 Apple 健身开关卡
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Color.white)
                                .frame(width: 40, height: 40)
                            Image(systemName: "heart.fill")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundColor(Color(red: 1.0, green: 0.22, blue: 0.42))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("写入 Apple 健身")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(AppTheme.text)
                            Text("保存骑行记录、轨迹路线并点亮健身圆环")
                                .font(.system(size: 11.5))
                                .foregroundColor(AppTheme.sub)
                        }
                        Spacer()
                        Toggle("", isOn: $saveToHealth)
                            .labelsHidden()
                            .tint(AppTheme.green)
                    }
                    .padding(14)
                    .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(saveToHealth ? AppTheme.green.opacity(0.45) : AppTheme.stroke.opacity(0.25), lineWidth: 1)
                    )

                    if let msg = healthAlertMsg {
                        Text(msg)
                            .font(.caption)
                            .foregroundColor(AppTheme.warningText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    // 底部操作按钮
                    HStack(spacing: 10) {
                        Button {
                            if let url = try? RideRecorder.shared.export(ride) {
                                shareURL = url
                            }
                        } label: {
                            Text("导出含心率 GPX")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundColor(AppTheme.text)
                                .frame(maxWidth: .infinity)
                                .frame(height: 50)
                                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 14).stroke(AppTheme.stroke.opacity(0.35), lineWidth: 0.8))
                        }
                        .buttonStyle(.plain)

                        Button {
                            saving = true
                            session.confirmSave(saveToHealth: saveToHealth) { err in
                                saving = false
                                if let err { healthAlertMsg = err }
                            }
                        } label: {
                            Text(saving ? "保存中..." : "保存本次骑行")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(.black)
                                .frame(maxWidth: .infinity)
                                .frame(height: 50)
                                .background(AppTheme.green, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(saving)
                    }

                    Button("放弃记录") {
                        confirmDiscard = true
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(AppTheme.red)
                    .padding(.top, 4)
                }
                .padding(16)
            }
            .background(AppTheme.bg.ignoresSafeArea())
            .navigationTitle("结束本次骑行")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("继续骑行") { session.cancelFinish() }
                }
            }
            .alert("放弃本次骑行？", isPresented: $confirmDiscard) {
                Button("放弃", role: .destructive) { session.discardRide() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("本次轨迹与运动数据将被清空，不会保存。")
            }
            .sheet(isPresented: Binding(get: { shareURL != nil }, set: { if !$0 { shareURL = nil } })) {
                if let url = shareURL { CyclingShareSheet(items: [url]) }
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 骑行复盘详情页（历史点击进入：轨迹 + 三轴曲线 + Z1-Z5 区间分布 + 分圈表 + GPX 导出）

struct CyclingDetailView: View {
    let ride: RideRecorder.Ride
    @Environment(\.dismiss) private var dismiss
    @State private var shareURL: URL? = nil
    @State private var confirmDelete = false

    var body: some View {
        let km = ride.meters / 1000.0
        let sec = max(1, ride.movingSec ?? (ride.ended?.timeIntervalSince(ride.started) ?? 1))
        let avgKmh = (ride.meters / sec) * 3.6

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                CyclingTrackMapView(fixes: ride.fixes, followUser: false)
                    .frame(height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                // 6 格核心数据
                let cols = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]
                LazyVGrid(columns: cols, spacing: 10) {
                    detailStat("总里程", String(format: "%.2f km", km))
                    detailStat("移动时长", CyclingFormat.durationHMS(sec))
                    detailStat("平均时速", String(format: "%.1f km/h", avgKmh))
                    detailStat("最高时速", String(format: "%.1f km/h", ride.maxKmh ?? avgKmh))
                    detailStat("累计爬升", "+\(Int((ride.ascentM ?? 0).rounded())) m")
                    detailStat("均 / 极心率", (ride.avgHr ?? 0) > 0 ? "\(ride.avgHr!) / \(ride.maxHr ?? ride.avgHr!)" : "--")
                }

                // 速度 / 心率 / 海拔叠加曲线
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("速度 · 心率 · 海拔曲线")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(AppTheme.text)
                        Spacer()
                        HStack(spacing: 8) {
                            legendDot(AppTheme.chartCyan, "速度")
                            legendDot(Color(red: 1.0, green: 0.28, blue: 0.44), "心率")
                            legendDot(AppTheme.green, "海拔")
                        }
                    }
                    CyclingMultiChartView(fixes: ride.fixes)
                        .frame(height: 135)
                }
                .padding(14)
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                // 心率区间 Z1-Z5 分布
                if let zs = ride.zoneSeconds, zs.reduce(0, +) > 0 {
                    let totalZ = max(1, zs.reduce(0, +))
                    VStack(alignment: .leading, spacing: 8) {
                        Text("心率区间分布")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(AppTheme.text)
                        ForEach(CyclingHRZone.allCases, id: \.rawValue) { z in
                            let s = zs[z.rawValue - 1]
                            let ratio = Double(s) / Double(totalZ)
                            HStack(spacing: 8) {
                                Text("\(z.shortName) \(z.label)")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(AppTheme.sub)
                                    .frame(width: 58, alignment: .leading)
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(AppTheme.sunken)
                                        Capsule().fill(z.color).frame(width: max(4, geo.size.width * ratio))
                                    }
                                }
                                .frame(height: 9)
                                Text(CyclingFormat.durationMS(Double(s)))
                                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundColor(AppTheme.text)
                                    .frame(width: 46, alignment: .trailing)
                            }
                        }
                    }
                    .padding(14)
                    .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                // 分圈记录表
                if let laps = ride.laps, !laps.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("分圈记录（LAP）")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(AppTheme.text)
                        ForEach(laps) { lap in
                            HStack {
                                Text("第 \(lap.index) 圈")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(AppTheme.text)
                                    .frame(width: 56, alignment: .leading)
                                Text(String(format: "%.2f km", lap.meters / 1000.0))
                                    .font(.system(size: 13, design: .rounded))
                                    .foregroundColor(AppTheme.sub)
                                Spacer()
                                Text(String(format: "%.1f km/h", lap.avgKmh))
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .foregroundColor(AppTheme.text)
                                if lap.avgHr > 0 {
                                    Text("♥ \(lap.avgHr)")
                                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                        .foregroundColor(Color(red: 1.0, green: 0.28, blue: 0.44))
                                        .frame(width: 54, alignment: .trailing)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .padding(14)
                    .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                // 导出 GPX + 删除
                HStack(spacing: 10) {
                    Button {
                        if let url = try? RideRecorder.shared.export(ride) { shareURL = url }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.up")
                            Text("导出含心率 GPX")
                                .font(.system(size: 14.5, weight: .semibold))
                        }
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(AppTheme.green, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        confirmDelete = true
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(AppTheme.red)
                            .frame(width: 52, height: 48)
                            .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.red.opacity(0.35), lineWidth: 0.9))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除本次骑行记录")
                }
            }
            .padding(16)
        }
        .background(AppTheme.bg.ignoresSafeArea())
        .navigationTitle(CyclingFormat.daySlotTitle(ride.started))
        .navigationBarTitleDisplayMode(.inline)
        .alert("删除这条骑行记录？", isPresented: $confirmDelete) {
            Button("删除", role: .destructive) {
                RideRecorder.shared.remove(ride)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后本次骑行轨迹与心率分析数据无法恢复。")
        }
        .sheet(isPresented: Binding(get: { shareURL != nil }, set: { if !$0 { shareURL = nil } })) {
            if let url = shareURL { CyclingShareSheet(items: [url]) }
        }
    }

    private func detailStat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundColor(AppTheme.sub)
            Text(value).font(.system(size: 15, weight: .bold, design: .rounded)).foregroundColor(AppTheme.text).lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func legendDot(_ col: Color, _ txt: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(col).frame(width: 6, height: 6)
            Text(txt).font(.system(size: 10.5)).foregroundColor(AppTheme.sub)
        }
    }
}

// MARK: - 健身参数设置弹窗

struct FitnessSettingsSheet: View {
    @ObservedObject private var session = CyclingSession.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Form {
                Section("骑行与心率参数") {
                    Stepper("年龄：\(session.profile.age) 岁（最大心率 \(session.profile.effectiveMaxHr)）",
                            value: $session.profile.age, in: 14...80)
                    Stepper("人重：\(Int(session.profile.riderKg)) kg",
                            value: $session.profile.riderKg, in: 35...140, step: 1)
                    Stepper("车重：\(String(format: "%.1f", session.profile.bikeKg)) kg",
                            value: $session.profile.bikeKg, in: 5...25, step: 0.5)
                    Stepper("每周骑行目标：\(Int(session.profile.weeklyGoalKm)) km",
                            value: $session.profile.weeklyGoalKm, in: 20...500, step: 10)
                }
                Section("自动暂停") {
                    Toggle("停车自动暂停计时", isOn: $session.profile.autoPauseEnabled)
                    if session.profile.autoPauseEnabled {
                        Stepper("暂停阈值：\(String(format: "%.1f", session.profile.autoPauseKmh)) km/h",
                                value: $session.profile.autoPauseKmh, in: 1.0...6.0, step: 0.5)
                    }
                }
                Section("Apple Watch 联动说明") {
                    Text("开始自由骑行或路线骑行后，Watch 端将自动切入骑行健身模式并实时回传心率与热量至手机与圆屏；结束骑行时可在弹窗中手动勾选是否写入 Apple 健身。")
                        .font(.caption)
                        .foregroundColor(AppTheme.sub)
                }
            }
            .navigationTitle("健身与码表设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 顶部正在骑行胶囊横幅（退回其他 Tab 时一键返回实时码表）

struct ActiveCyclingBanner: View {
    @ObservedObject private var session = CyclingSession.shared
    @ObservedObject private var independent = WebMotorSession.shared

    var body: some View {
        // 路线骑行中已由顶部 ActiveNavigationBanner 统一承接，避免叠加两条横幅
        if session.isActive && !session.showLiveScreen && !(independent.running && independent.fitnessCyclingActive) {
            Button {
                session.showLiveScreen = true
            } label: {
                HStack(spacing: 10) {
                    Circle()
                        .fill(session.isPaused ? Color.orange : Color(red: 0.24, green: 0.92, blue: 0.54))
                        .frame(width: 8, height: 8)
                    Text(session.isPaused ? "骑行已暂停" : "正在骑行")
                        .font(.system(size: 13, weight: .bold))
                    Text("\(String(format: "%.1f", session.speedKmh)) km/h · \(String(format: "%.2f", session.distanceM / 1000.0)) km")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    if session.watchHrFresh && session.liveHr > 0 {
                        Text("♥ \(session.liveHr)")
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .foregroundColor(session.hrZone.color)
                    }
                    Spacer()
                    Text("返回码表")
                        .font(.system(size: 12, weight: .bold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(red: 0.08, green: 0.22, blue: 0.14), in: Capsule())
                .overlay(Capsule().stroke(AppTheme.green.opacity(0.45), lineWidth: 1))
                .padding(.horizontal, 16)
                .padding(.top, 6)
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - 图形绘制组件（迷你轨迹、三轴曲线、轨迹地图、分享）

private struct MiniTrackThumbnail: View {
    let fixes: [RideRecorder.Fix]

    var body: some View {
        Canvas { ctx, size in
            guard fixes.count >= 2 else {
                let p = Path(ellipseIn: CGRect(x: size.width * 0.35, y: size.height * 0.35, width: size.width * 0.3, height: size.height * 0.3))
                ctx.stroke(p, with: .color(AppTheme.green.opacity(0.5)), lineWidth: 2)
                return
            }
            var minLat = fixes[0].lat, maxLat = fixes[0].lat
            var minLng = fixes[0].lng, maxLng = fixes[0].lng
            for f in fixes {
                if f.lat < minLat { minLat = f.lat }; if f.lat > maxLat { maxLat = f.lat }
                if f.lng < minLng { minLng = f.lng }; if f.lng > maxLng { maxLng = f.lng }
            }
            let dLat = max(0.0005, maxLat - minLat)
            let dLng = max(0.0005, maxLng - minLng)
            let pad: CGFloat = 8
            let w = size.width - pad * 2, h = size.height - pad * 2
            var path = Path()
            for (idx, f) in fixes.enumerated() {
                let x = pad + CGFloat((f.lng - minLng) / dLng) * w
                let y = pad + (1.0 - CGFloat((f.lat - minLat) / dLat)) * h
                if idx == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.stroke(path, with: .color(AppTheme.green), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }
    }
}

private struct CyclingMultiChartView: View {
    let fixes: [RideRecorder.Fix]

    var body: some View {
        Canvas { ctx, size in
            guard fixes.count >= 2 else {
                let text = Text("骑行采样点不足，暂无法生成曲线").font(.caption).foregroundColor(AppTheme.sub)
                ctx.draw(text, at: CGPoint(x: size.width / 2, y: size.height / 2))
                return
            }
            let step = max(1, fixes.count / 90)
            let pts = stride(from: 0, to: fixes.count, by: step).map { fixes[$0] }
            let n = pts.count
            guard n >= 2 else { return }

            let speeds = pts.map { $0.speed * 3.6 }
            let maxSpd = max(15.0, speeds.max() ?? 30.0)
            let eles = pts.compactMap { $0.ele }
            let minEle = eles.min() ?? 0, maxEle = max(minEle + 10, eles.max() ?? 10)
            let hrs = pts.compactMap { $0.hr }.filter { $0 > 0 }
            let minHr = Double(max(60, (hrs.min() ?? 90) - 10))
            let maxHr = Double(max(150, (hrs.max() ?? 170) + 10))

            // 1. 海拔填充面
            if !eles.isEmpty {
                var elePath = Path()
                for i in 0..<n {
                    let x = size.width * CGFloat(i) / CGFloat(n - 1)
                    let e = pts[i].ele ?? minEle
                    let y = size.height - CGFloat((e - minEle) / (maxEle - minEle)) * (size.height * 0.55)
                    if i == 0 { elePath.move(to: CGPoint(x: x, y: y)) } else { elePath.addLine(to: CGPoint(x: x, y: y)) }
                }
                elePath.addLine(to: CGPoint(x: size.width, y: size.height))
                elePath.addLine(to: CGPoint(x: 0, y: size.height))
                elePath.closeSubpath()
                ctx.fill(elePath, with: .linearGradient(
                    Gradient(colors: [AppTheme.green.opacity(0.28), AppTheme.green.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: size.height * 0.4),
                    endPoint: CGPoint(x: 0, y: size.height)
                ))
            }

            // 2. 速度曲线（青蓝）
            var spdPath = Path()
            for i in 0..<n {
                let x = size.width * CGFloat(i) / CGFloat(n - 1)
                let y = size.height * (0.92 - CGFloat(speeds[i] / maxSpd) * 0.80)
                if i == 0 { spdPath.move(to: CGPoint(x: x, y: y)) } else { spdPath.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.stroke(spdPath, with: .color(AppTheme.chartCyan), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

            // 3. 心率曲线（珊瑚玫红）
            if !hrs.isEmpty {
                var hrPath = Path()
                var started = false
                for i in 0..<n {
                    guard let hr = pts[i].hr, hr > 0 else { continue }
                    let x = size.width * CGFloat(i) / CGFloat(n - 1)
                    let norm = max(0, min(1, (Double(hr) - minHr) / (maxHr - minHr)))
                    let y = size.height * (0.90 - CGFloat(norm) * 0.80)
                    if !started { hrPath.move(to: CGPoint(x: x, y: y)); started = true }
                    else { hrPath.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(hrPath, with: .color(Color(red: 1.0, green: 0.28, blue: 0.44)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

private struct CyclingTrackMapView: UIViewRepresentable {
    let fixes: [RideRecorder.Fix]
    let followUser: Bool
    var overview: Bool = false
    var heading: Double = 0
    var routeCoords: [CLLocationCoordinate2D] = []
    var routeKey: String = ""
    var riderPosition: CLLocationCoordinate2D? = nil
    var hideSystemBlueDot: Bool = false
    var onUserCameraChange: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        let c = Coordinator()
        c.onUserCameraChange = onUserCameraChange
        return c
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsUserLocation = followUser && !hideSystemBlueDot
        map.isRotateEnabled = true
        map.isPitchEnabled = true
        map.showsBuildings = true
        map.showsCompass = false
        map.overrideUserInterfaceStyle = .dark
        context.coordinator.attachGestures(to: map)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let c = context.coordinator
        c.onUserCameraChange = onUserCameraChange
        map.showsUserLocation = followUser && !hideSystemBlueDot

        // 1. 规划导航路线（国内已是 GCJ-02 零偏移，仅在路线变更时重绘防闪烁）
        let desiredKey = routeCoords.count >= 2 ? "\(routeKey)-\(routeCoords.count)" : ""
        if c.appliedRouteKey != desiredKey {
            c.appliedRouteKey = desiredKey
            c.didFitOverview = false
            if let oldRoute = c.routeOverlay { map.removeOverlay(oldRoute); c.routeOverlay = nil }
            if !c.routePins.isEmpty { map.removeAnnotations(c.routePins); c.routePins.removeAll() }
            if routeCoords.count >= 2 {
                let poly = MKPolyline(coordinates: routeCoords, count: routeCoords.count)
                poly.title = "route"
                map.addOverlay(poly, level: .aboveRoads)
                c.routeOverlay = poly
                if let first = routeCoords.first {
                    let s = MKPointAnnotation(); s.coordinate = first; s.title = "起"
                    map.addAnnotation(s); c.routePins.append(s)
                }
                if let last = routeCoords.last {
                    let e = MKPointAnnotation(); e.coordinate = last; e.title = "终"
                    map.addAnnotation(e); c.routePins.append(e)
                }
            }
        }

        // 2. 已骑行轨迹折线（RideRecorder.Fix 存 WGS-84，国内显示自动 wgsToGcj 精准贴合高德底图道路，海外 outOfChina 自动原样透传）
        if c.lastTrackCount != fixes.count {
            c.lastTrackCount = fixes.count
            if let oldTrack = c.trackOverlay { map.removeOverlay(oldTrack); c.trackOverlay = nil }
            if fixes.count >= 2 {
                let displayCoords = fixes.map { f -> CLLocationCoordinate2D in
                    let g = MapGeo.wgsToGcj(f.lat, f.lng)
                    return CLLocationCoordinate2D(latitude: g.lat, longitude: g.lng)
                }
                let poly = MKPolyline(coordinates: displayCoords, count: displayCoords.count)
                poly.title = "track"
                map.addOverlay(poly, level: .aboveRoads)
                c.trackOverlay = poly
            }
        }

        // 3. 骑手移动车标（车头向上 3D 跟车时箭头朝正上，俯瞰全景时按实际航向旋转）
        let normCourse = ((heading.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
        c.isHeadingUpFollow = followUser && !overview
        c.riderHeadingDeg = normCourse

        let activeCoord: CLLocationCoordinate2D? = riderPosition ?? fixes.last.map { f in
            let g = MapGeo.wgsToGcj(f.lat, f.lng)
            return CLLocationCoordinate2D(latitude: g.lat, longitude: g.lng)
        }

        if let pos = activeCoord, hideSystemBlueDot {
            if let pin = c.riderPin {
                pin.coordinate = pos
                if let v = map.view(for: pin) {
                    let angleRad = c.isHeadingUpFollow ? 0 : CGFloat(normCourse * .pi / 180.0)
                    v.transform = CGAffineTransform(rotationAngle: angleRad)
                }
            } else {
                let pin = MKPointAnnotation(); pin.coordinate = pos; pin.title = "rider"
                map.addAnnotation(pin); c.riderPin = pin
            }
        } else if let pin = c.riderPin {
            map.removeAnnotation(pin); c.riderPin = nil
        }

        // 4. 相机控制：第一人称车头向上 3D 俯仰跟车 / 看全程北朝上俯瞰
        if overview {
            if !c.didFitOverview {
                let targetPoly = c.routeOverlay ?? c.trackOverlay
                if let poly = targetPoly {
                    c.didFitOverview = true
                    c.programmatic = true
                    let flatCam = MKMapCamera(lookingAtCenter: map.centerCoordinate, fromDistance: max(1200, map.camera.centerCoordinateDistance), pitch: 0, heading: 0)
                    map.setCamera(flatCam, animated: false)
                    map.setVisibleMapRect(poly.boundingMapRect, edgePadding: UIEdgeInsets(top: 110, left: 32, bottom: 56, right: 32), animated: true)
                    c.programmatic = false
                }
            }
        } else if followUser {
            c.didFitOverview = false
            let centerPos: CLLocationCoordinate2D? = activeCoord ?? LocationService.shared.location.map { loc in
                let g = MapGeo.wgsToGcj(loc.coordinate.latitude, loc.coordinate.longitude)
                return CLLocationCoordinate2D(latitude: g.lat, longitude: g.lng)
            }
            if let pos = centerPos {
                // 前视偏移 ~65m，让骑手车标落在屏幕中下部，前方道路视野最大且不被顶部胶囊遮挡
                let rad = normCourse * .pi / 180.0
                let aheadMeters = 65.0
                let dLat = (aheadMeters * cos(rad)) / 111320.0
                let dLng = (aheadMeters * sin(rad)) / max(1.0, 111320.0 * cos(pos.latitude * .pi / 180.0))
                let lookCenter = CLLocationCoordinate2D(latitude: pos.latitude + dLat, longitude: pos.longitude + dLng)
                let camera = MKMapCamera(
                    lookingAtCenter: lookCenter,
                    fromDistance: 440,
                    pitch: 52,
                    heading: normCourse
                )
                c.programmatic = true
                map.setCamera(camera, animated: c.hasSetInitialCamera)
                c.hasSetInitialCamera = true
                c.programmatic = false
            }
        } else if !followUser && !hideSystemBlueDot {
            // 历史详情/结束弹窗静态全景
            if !c.didFitOverview, let poly = c.trackOverlay ?? c.routeOverlay {
                c.didFitOverview = true
                c.programmatic = true
                map.setVisibleMapRect(poly.boundingMapRect, edgePadding: UIEdgeInsets(top: 26, left: 26, bottom: 26, right: 26), animated: false)
                c.programmatic = false
            }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var appliedRouteKey = ""
        var lastTrackCount = -1
        var routeOverlay: MKPolyline?
        var trackOverlay: MKPolyline?
        var routePins: [MKPointAnnotation] = []
        var riderPin: MKPointAnnotation?
        var programmatic = false
        var didFitOverview = false
        var hasSetInitialCamera = false
        var isHeadingUpFollow = true
        var riderHeadingDeg: Double = 0
        var onUserCameraChange: (() -> Void)?

        func attachGestures(to map: MKMapView) {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleUserGesture(_:)))
            pan.cancelsTouchesInView = false
            pan.delegate = self
            map.addGestureRecognizer(pan)
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handleUserGesture(_:)))
            pinch.cancelsTouchesInView = false
            pinch.delegate = self
            map.addGestureRecognizer(pinch)
        }

        @objc private func handleUserGesture(_ g: UIGestureRecognizer) {
            guard g.state == .began, !programmatic else { return }
            onUserCameraChange?()
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let poly = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: poly)
                if poly.title == "route" {
                    r.strokeColor = UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.88)
                    r.lineWidth = 6.5
                } else {
                    r.strokeColor = UIColor(red: 0.24, green: 0.94, blue: 0.54, alpha: 1.0)
                    r.lineWidth = 5.2
                }
                r.lineCap = .round
                r.lineJoin = .round
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation { return nil }
            let title = annotation.title ?? ""
            let id = "cyc-pin-\(title)"
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: id)
            v.annotation = annotation
            let isRider = (title == "rider")
            if isRider {
                v.image = Self.makeRiderChevron()
                let angleRad = isHeadingUpFollow ? 0 : CGFloat(riderHeadingDeg * .pi / 180.0)
                v.transform = CGAffineTransform(rotationAngle: angleRad)
            } else {
                let d: CGFloat = 11
                let fill: UIColor = (title == "起") ? .systemGreen : .systemRed
                let renderer = UIGraphicsImageRenderer(size: CGSize(width: d + 4, height: d + 4))
                v.image = renderer.image { ctx in
                    let cg = ctx.cgContext
                    cg.setFillColor(fill.cgColor)
                    cg.fillEllipse(in: CGRect(x: 2, y: 2, width: d, height: d))
                    cg.setStrokeColor(UIColor.white.cgColor)
                    cg.setLineWidth(1.5)
                    cg.strokeEllipse(in: CGRect(x: 2, y: 2, width: d, height: d))
                }
                v.transform = .identity
            }
            v.centerOffset = .zero
            v.canShowCallout = false
            v.displayPriority = isRider ? .required : .defaultHigh
            return v
        }

        /// 导航第一人称前进方向发光三角车标（高对比白描边 + 翠绿箭体）
        private static func makeRiderChevron() -> UIImage {
            let size = CGSize(width: 34, height: 34)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let cg = ctx.cgContext
                // 柔和外光晕
                cg.setFillColor(UIColor(red: 0.20, green: 0.92, blue: 0.56, alpha: 0.28).cgColor)
                cg.fillEllipse(in: CGRect(x: 2, y: 2, width: 30, height: 30))
                // 导航方向箭头（尖端朝上）
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 17, y: 4))
                path.addLine(to: CGPoint(x: 28, y: 27))
                path.addLine(to: CGPoint(x: 17, y: 22))
                path.addLine(to: CGPoint(x: 6, y: 27))
                path.close()
                cg.addPath(path.cgPath)
                cg.setFillColor(UIColor(red: 0.18, green: 0.92, blue: 0.54, alpha: 1).cgColor)
                cg.fillPath()
                cg.addPath(path.cgPath)
                cg.setStrokeColor(UIColor.white.cgColor)
                cg.setLineWidth(2.2)
                cg.setLineJoin(.round)
                cg.strokePath()
            }
        }
    }
}

private struct CyclingShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

enum CyclingFormat {
    static func durationHMS(_ sec: Double) -> String {
        let total = max(0, Int(sec.rounded()))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }

    static func durationMS(_ sec: Double) -> String {
        let total = max(0, Int(sec.rounded()))
        let m = total / 60, s = total % 60
        return String(format: "%02d:%02d", m, s)
    }

    static func durationHM(_ sec: Double) -> String {
        let totalMin = max(0, Int((sec / 60.0).rounded()))
        let h = totalMin / 60, m = totalMin % 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    static func daySlotTitle(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM月dd日"
        let hr = Calendar.current.component(.hour, from: date)
        let slot: String
        switch hr {
        case 5..<11: slot = "晨骑"
        case 11..<14: slot = "午骑"
        case 14..<18: slot = "下午骑行"
        default: slot = "夜骑"
        }
        return "\(f.string(from: date)) \(slot)"
    }
}
