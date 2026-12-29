import SwiftUI
import CoreLocation
import AVFoundation
import UIKit
import MapKit

/// 版本：跟随 App 版本（见 Config.swift）
///
/// 主界面：圆屏连接状态、搜索目的地 / 导入高德分享路线、选路线、开始导航、巡航、圆屏设置、Key 设置、调试信息
///
/// iOS v0.16.2.36 Path A 壳：
/// - **iOS 26+**：系统 `TabView` 浮动 Liquid Glass 底栏（导航 / 行程 / 圆屏 / 我的）
/// - **iOS 15–25**：回退自定义底栏 / Duo 竖轨（旧 soft-wash）
/// - Duo：优先系统 `sidebarAdaptable` 侧栏（贴信号/电量同侧），禁止自绘左轨 / Duo 底栏
/// - 保留设备连接动画 overlay；不改 `UITabBarAppearance` 自定义背景（会扼杀系统玻璃）
struct ContentView: View {
    @ObservedObject var ble = BleLink.shared
    @ObservedObject var navi = NaviBridge.shared
    @ObservedObject var independent = WebMotorSession.shared
    @ObservedObject var search = SearchService.shared
    @ObservedObject var settings = Settings.shared
    @ObservedObject var weather = Weather.shared
    @ObservedObject var map = MapFeeder.shared
    @ObservedObject var extLight = ExternalLightReceiver.shared
    @ObservedObject var history = History.shared
    @ObservedObject var favorites = Favorites.shared
    @ObservedObject private var connectAnim = ConnectAnimationCoordinator.shared
    @ObservedObject private var rides = RideRecorder.shared
    @ObservedObject private var cycling = CyclingSession.shared
    @State private var page = 0
    /// Path A：true = `.onScrollDown`（可收起）；false = `.never`（强制展开四键）。
    /// 系统 `.onScrollDown`  alone 往往只在滚回顶部才展开；Music 在触底/上滑也会展开 —— 用滚动几何补齐。
    @State private var tabMinimizeOnScrollDown = true
    @State private var showWebMotor = false
    @State private var independentMode: IndependentMode = .motorcycle
    @State private var webMotorForFitness = false
    @State private var showRides = false
    @AppStorage("voice_rate") private var voiceRate = Double(AVSpeechUtteranceDefaultSpeechRate)
    @AppStorage("voice_pitch") private var voicePitch = 1.0
    @AppStorage("voice_id") private var voiceID = ""

    @State private var query = ""
    @State private var dest: SearchService.Place?
    @State private var showNavi = false
    @State private var showDebug = false
    @State private var debugCopied = false
    @State private var showKeys = false                 // iOS v0.7 填写地图 Key 页面
    private static var keyPrompted = false              // 这次打开 App 已经提醒过填 key 了
    @State private var shareBusy = false
    @State private var shareStatus = ""
    @State private var cruiseNote = ""
    @State private var addingVia = false               // 正在搜途经点
    @State private var pickingStart = false            // 0.16.2.182：正在搜起点
    // 首页海外导航（新架构）：起点/途经点/终点用独立的 MotorPoint，不碰高德 navi 状态
    @State private var ovStart: MotorPoint?             // nil = 当前定位
    @State private var ovStartName = "我的位置"
    @State private var ovVias: [MotorPoint] = []        // 0.16.2.247：海外途经点（最多 3 个）
    @State private var ovEnd: MotorPoint?
    @State private var ovRoutes: [MotorRoute] = []
    @State private var ovSelected = 0
    @State private var ovBusy = false
    @State private var ovMsg = ""
    @State private var ovPicking: Int = 0               // 0=无（点选默认设终点）/ 1=选起点 / 2=选终点 / 3=加途经点
    // 0.16.2.220（审核 H6）：海外规划代际保护（照 IndependentPlanner 的 generation+cancel）
    @State private var ovPlanGeneration = 0
    @State private var ovPlanTask: Task<Void, Never>?
    /// musicA.41：圆屏设置四分页（壁纸 / 六槽 / 音乐 / 方向·亮度）
    @State private var roundSettingsTab = 0
    @State private var cacheSizeText = ""
    @State private var showClearCacheConfirm = false
    // 0.16.2.253 NavKit 零 TabBar 全屏沉浸式地图首页状态
    @State private var droppedPoi: NavKitDroppedPoi? = nil
    @State private var poiResolveGen = 0
    @State private var recenterToken = 0
    @State private var showSearchSheet = false
    @State private var showHistorySheet = false
    @State private var showFitnessSheet = false
    @State private var showHubSheet = false
    @State private var hubTab = 0 // 0=圆屏 1=设置与我的
    @State private var showVehiclePickerSheet = false
    @State private var appleMusicAuthGranted = MusicBridge.shared.appleMusicAuthorized
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @Environment(\.colorScheme) private var colorScheme

    // 语义色（自动白夜）：转发到 AppTheme 的 dynamic 色，
    // KeySetupView / RotationDial / Weather 等文件还引用这些旧名字，不用改就能跟随白夜切换
    static let bg = AppTheme.bg
    static let card = AppTheme.card
    static let stroke = AppTheme.stroke
    static let pink = AppTheme.pink
    static let cyan = AppTheme.cyan
    static let sub = AppTheme.sub

    var body: some View {
        GeometryReader { geo in
            // 冷启动 GeometryReader 常先给 0×0，再跳到真机尺寸。0.16.2.72 起行程/圆屏
            // 在 wide 分支换根视图，0→真机瞬间会 AttributeGraph 崩（Duo/iPad 闪退）。
            // 尺寸未就绪时只铺底，就绪后再建壳，避免 wide/rail 首帧翻转。
            let layoutReady = geo.size.width > 100 && geo.size.height > 100
            let wide = TabLayout.isWide(size: geo.size, hSizeClass: hSizeClass)
            ZStack {
                ContentView.bg.ignoresSafeArea()
                if layoutReady {
                    // 0.16.2.253：NavKit 级全屏纯净地图 + 顶部灵动收缩蓝牙胶囊 + 零 TabBar 沉浸交互壳
                    navKitHomeShell(wide: wide)
                }
            }
            .fullScreenCover(isPresented: $showWebMotor) { WebMotorView(mode: independentMode, forFitnessCycling: webMotorForFitness) }
            .fullScreenCover(isPresented: $cycling.showLiveScreen) { CyclingLiveView() }
            .sheet(isPresented: $showRides) { NavigationView { RideHistoryView() }.navigationViewStyle(.stack) }
            .sheet(isPresented: $showHistorySheet) {
                NavigationView {
                    ScrollView {
                        TripsOverviewView(wideSplit: wide)
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                            .padding(.bottom, 32)
                    }
                    .background(AppTheme.bg.ignoresSafeArea())
                    .navigationTitle("行程与历史")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showHistorySheet = false }
                        }
                    }
                }
                .navigationViewStyle(.stack)
            }
            .sheet(isPresented: $showFitnessSheet) {
                NavigationView {
                    ScrollView {
                        FitnessTabView(wide: wide) {
                            showFitnessSheet = false
                            if !independent.running { independent.arrived = false }
                            webMotorForFitness = true
                            independentMode = .bicycle
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { showWebMotor = true }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 32)
                    }
                    .background(AppTheme.bg.ignoresSafeArea())
                    .navigationTitle("健身骑行")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showFitnessSheet = false }
                        }
                    }
                }
                .navigationViewStyle(.stack)
            }
            .sheet(isPresented: $showHubSheet) { navKitHubSheet(wide: wide) }
            .sheet(isPresented: $showSearchSheet) { navKitSearchSheet }
            .sheet(isPresented: $showVehiclePickerSheet) { navKitVehiclePickerSheet }
            .fullScreenCover(isPresented: $showNavi) { NaviScreen() }
            .sheet(isPresented: $showKeys) { KeySetupView() }
            .overlay(alignment: .top) {
                LowBatteryBanner()
                    .padding(.top, 8)
                    .zIndex(40)
            }
            .overlay {
                // 连接动画整层保留，叠在系统壳之上（Path A 决策锁定）
                if connectAnim.isPresented {
                    ConnectSheetView()
                        .transition(.opacity)
                        .zIndex(50)
                }
            }
            .animation(.easeOut(duration: 0.35), value: connectAnim.isPresented)
            .onAppear {
                // 延后一拍，避开与首帧布局 / BleLink 自动重连同栈抢主线程
                DispatchQueue.main.async { TpmsManager.shared.start() }
                softenSegmentedChrome()
                // Path A：显式避免自定义 UITabBarAppearance 背景扼杀 iOS 26 Liquid Glass
                Self.stripCustomTabBarAppearance()
                let needKey = settings.overseasNav
                    ? (settings.overseasProvider == .google && settings.googleKeyInUse.isEmpty)
                    : settings.keysMissing
                if !ContentView.keyPrompted && needKey {
                    ContentView.keyPrompted = true
                    showKeys = true
                }
            }
            .onOpenURL { url in
                guard url.scheme == "motonav",
                      let t = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "t" })?.value
                else { return }
                importShare(t)
            }
        }
    }

    /// Path A · iOS 26+ 系统 TabView（浮动 Liquid Glass 由系统提供）。
    /// Duo：`preferSidebar` 时用 `sidebarAdaptable`，侧栏跟系统贴在信号/电量同侧，不自绘左轨。
    @available(iOS 26.0, *)
    @ViewBuilder
    private func pathASystemTabShell(wide: Bool, preferSidebar: Bool, coverCompact: Bool) -> some View {
        // Duo / 宽屏：系统侧栏（sidebarAdaptable）；侧栏边 = 信号/电量同侧，禁止自绘游离竖轨 / Duo 底栏
        // minimize：下滚可收起；触底 / 上滑 / 回顶 → `.never` 强制展开（对齐 Music 触底恢复四键）
        if preferSidebar {
            pathATabView(wide: wide, coverCompact: coverCompact)
                .tabViewStyle(.sidebarAdaptable)
                .tabBarMinimizeBehavior(tabMinimizeOnScrollDown ? .onScrollDown : .never)
        } else {
            pathATabView(wide: wide, coverCompact: coverCompact)
                .tabBarMinimizeBehavior(tabMinimizeOnScrollDown ? .onScrollDown : .never)
        }
    }

    @available(iOS 26.0, *)
    private func pathATabView(wide: Bool, coverCompact: Bool) -> some View {
        TabView(selection: $page) {
            systemTabPage(wide: wide, coverCompact: coverCompact, tab: 0).tabItem {
                Label(TabSpec.titles[0], systemImage: page == 0 ? TabSpec.fillIcons[0] : TabSpec.icons[0])
            }.tag(0)
            systemTabPage(wide: wide, coverCompact: coverCompact, tab: 1).tabItem {
                Label(TabSpec.titles[1], systemImage: page == 1 ? TabSpec.fillIcons[1] : TabSpec.icons[1])
            }.tag(1)
            systemTabPage(wide: wide, coverCompact: coverCompact, tab: 2).tabItem {
                Label(TabSpec.titles[2], systemImage: page == 2 ? TabSpec.fillIcons[2] : TabSpec.icons[2])
            }.tag(2)
            systemTabPage(wide: wide, coverCompact: coverCompact, tab: 3).tabItem {
                Label(TabSpec.titles[3], systemImage: page == 3 ? TabSpec.fillIcons[3] : TabSpec.icons[3])
            }.tag(3)
            systemTabPage(wide: wide, coverCompact: coverCompact, tab: 4).tabItem {
                Label(TabSpec.titles[4], systemImage: page == 4 ? TabSpec.fillIcons[4] : TabSpec.icons[4])
            }.tag(4)
        }
        .tint(AppTheme.accent)
        .onChange(of: page) { _ in
            // 切 Tab 重置为可收起；新页从顶部开始，底栏应是完整四键
            tabMinimizeOnScrollDown = true
        }
    }

    /// 单个系统 Tab 根：固定 `tab` 内容，避免四页共用 `page` 开关导致错页。
    private func systemTabPage(wide: Bool, coverCompact: Bool, tab: Int) -> some View {
        NavigationView {
            VStack(spacing: 0) {
                ActiveNavigationBanner(showWebMotor: $showWebMotor, showNavi: $showNavi)
                ActiveCyclingBanner()
                pages(wide: wide, coverCompact: coverCompact, bottomPad: 24, forcedTab: tab, trackTabMinimize: true)
            }
            .background(ContentView.bg.ignoresSafeArea())
            .navigationBarHidden(true)
        }
        .navigationViewStyle(.stack)
    }

    /// iOS 15–25 回退：原自定义悬浮底栏 / Duo 右侧竖轨。
    @ViewBuilder
    private func legacyCustomShell(wide: Bool, rail: Bool, sysEdge: CGFloat, coverCompact: Bool) -> some View {
        ZStack {
            NavigationView {
                ZStack {
                    if rail {
                        HStack(spacing: 0) {
                            VStack(spacing: 0) {
                                ActiveNavigationBanner(showWebMotor: $showWebMotor, showNavi: $showNavi)
                                ActiveCyclingBanner()
                                pages(wide: wide, coverCompact: coverCompact, bottomPad: 128)
                            }
                            Color.clear.frame(width: max(66, sysEdge))
                        }
                        .ignoresSafeArea(.container, edges: .trailing)
                    } else {
                        VStack(spacing: 0) {
                            ActiveNavigationBanner(showWebMotor: $showWebMotor, showNavi: $showNavi)
                            ActiveCyclingBanner()
                            pages(wide: wide, coverCompact: coverCompact, bottomPad: 128)
                        }
                        .ignoresSafeArea(.container, edges: .bottom)
                    }
                }
                .background(ContentView.bg.ignoresSafeArea())
                .navigationBarHidden(true)
            }
            .navigationViewStyle(.stack)
            .id(page)

            if rail {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    rightRail(systemEdge: sysEdge)
                }
                .ignoresSafeArea(.container, edges: .trailing)
            } else {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    bottomBar
                }
            }
        }
    }

    /// 清掉可能残留的自定义 TabBar 外观，让 iOS 26 系统 Liquid Glass 生效。
    private static func stripCustomTabBarAppearance() {
        // 不调用 configureWithOpaqueBackground / 自定义 backgroundColor / shadowImage。
        // 恢复系统默认 appearance（iOS 26 下即为浮动液态玻璃）。
        let bar = UITabBar.appearance()
        let stock = UITabBarAppearance()
        stock.configureWithDefaultBackground()
        bar.standardAppearance = stock
        bar.scrollEdgeAppearance = stock
    }

    // MARK: 4 个页面（导航 / 行程 / 圆屏 / 我的）
    // 只挂载当前 Tab：原先 ZStack 四页保活会让滚动时仍评估圆盘 / 语音列表 / 地图等重视图，滑动明显卡顿
    // bottomPad：系统 TabView 用较小留白（安全区已含底栏）；旧自定义悬浮条仍要 128
    // forcedTab：Path A 每个系统 Tab 根传入固定页码；旧壳传 nil 则跟 `page`
    // trackTabMinimize：Path A 主 ScrollView 驱动触底/上滑展开四键
    private func pages(wide: Bool, coverCompact: Bool = false, bottomPad: CGFloat = 128, forcedTab: Int? = nil, trackTabMinimize: Bool = false) -> AnyView {
        let tab = forcedTab ?? page
        return AnyView(ScrollView {
            Group {
                if tab == 0 && wide {
                    // Duo / 宽屏：左规划/地图 · 右连接摘要 + 收藏（去掉「行程」「全部收藏」chip）
                    AnyView(HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 16) {
                            homeRegionPicker
                            homeTopCard(coverCompact: false)
                            AnyView(cruiseCard)
                        }
                        VStack(alignment: .leading, spacing: 16) {
                            AnyView(statusCard)
                            AnyView(favoritesCard)
                        }
                    })
                } else if tab == 1 {
                    // 同一入口：wideSplit 只改内部，避免 Path A 五 Tab 首帧 wide 翻转时换根视图闪退
                    AnyView(TripsOverviewView(wideSplit: wide))
                } else if tab == 2 {
                    AnyView(FitnessTabView(wide: wide) {
                        if !independent.running { independent.arrived = false }
                        webMotorForFitness = true
                        independentMode = .bicycle
                        showWebMotor = true
                    })
                } else if tab == 3 {
                    AnyView(deviceTabContent(wide: wide))
                } else {
                    AnyView(VStack(alignment: .leading, spacing: 16) {
                        if tab == 0 {
                            // 0.16.2.116 / FO-275：合并顶卡（brand+圆屏Tab设备+搜索，无「去哪儿」）→ 巡航第二卡
                            homeRegionPicker
                            homeTopCard(coverCompact: coverCompact)
                            AnyView(cruiseCard)
                            if !coverCompact {
                                AnyView(favoritesCard)
                            }
                        } else {
                            AnyView(settingsTabContent(coverCompact: coverCompact))
                        }
                    })
                }
            }.padding(.horizontal, 16).padding(.top, 16).padding(.bottom, bottomPad)
        }
        .modifier(PathATabMinimizeScrollMirror(enabled: trackTabMinimize, preferMinimize: $tabMinimizeOnScrollDown))
        .frame(maxWidth: wide ? 1080 : .infinity)
        .frame(maxWidth: .infinity))
    }

    /// 圆屏 Tab：窄屏单列；宽屏左 b7+TPMS / 右设置入口（同一函数，避免 wide 翻转换根）
    @ViewBuilder
    private func deviceTabContent(wide: Bool = false) -> some View {
        if wide {
            HStack(alignment: .top, spacing: 16) {
                deviceTabMainColumn(includeBadge: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 12) {
                    Text("圆屏设置入口")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(AppTheme.sub)
                        .padding(.top, 16)
                    deviceSettingsLink("显示", "sun.max") {
                        secondaryPage(title: "圆屏显示") { displayCard }
                    }
                    deviceSettingsLink("表盘工坊", "circle.grid.cross") {
                        secondaryPage(title: "圆屏设置") {
                            RoundSettingsPrefillPage(initialTab: 0) { tab in
                                settingsCardBody(tab: tab)
                            }
                        }
                    }
                    deviceSettingsLink("音乐控制", "music.note") {
                        secondaryPage(title: "圆屏设置") {
                            RoundSettingsPrefillPage(initialTab: 2) { tab in
                                settingsCardBody(tab: tab)
                            }
                        }
                    }
                    // rotate.right：iOS 15+ 稳妥；避免 rotate.3d（SF4/iOS16+）
                    deviceSettingsLink("方向·亮度", "rotate.right") {
                        secondaryPage(title: "圆屏设置") {
                            RoundSettingsPrefillPage(initialTab: 3) { tab in
                                settingsCardBody(tab: tab)
                            }
                        }
                    }
                    deviceSettingsLink("电子吧唧", "photo") {
                        secondaryPage(title: "电子吧唧") { DeviceBadgeCard() }
                    }
                }
                .frame(maxWidth: 320, alignment: .leading)
            }
        } else {
            deviceTabMainColumn(includeBadge: true)
        }
    }

    private func deviceTabMainColumn(includeBadge: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("圆屏")
                    .font(.system(size: 28, weight: .heavy, design: .rounded))
                    .foregroundColor(AppTheme.text)
                Spacer()
            }
            .padding(.top, 8)
            DeviceConnectionCard(
                displayDestination: { secondaryPage(title: "圆屏显示") { displayCard } },
                systemDestination: { secondaryPage(title: "圆屏设置") { settingsCard } }
            )
            if includeBadge {
                DeviceBadgeCard()
            }
            DeviceTpmsSection(showTestFrame: showDebug)
        }
    }

    private func deviceSettingsLink<Dest: View>(_ title: String, _ icon: String, @ViewBuilder dest: @escaping () -> Dest) -> some View {
        // LazyView：避免 Path A 预建四 Tab 时立刻展开 settingsCard 大树
        NavigationLink(destination: LazyView(dest())) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(AppTheme.accent)
                    .frame(width: 22)
                Text(title).font(.body.weight(.semibold)).foregroundColor(AppTheme.text)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(AppTheme.sub.opacity(0.7))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 14).fill(AppTheme.card))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 圆屏设置四分页内容（供预选入口复用；不在 onAppear 里改 ContentView 状态）
    @ViewBuilder
    private func settingsCardBody(tab: Binding<Int>) -> some View {
        CardView {
            Text("圆屏设置").foregroundColor(AppTheme.text).bold()
            Picker("圆屏设置分页", selection: tab) {
                Text("表盘").tag(0)
                Text("壁纸·开机").tag(1)
                Text("音乐").tag(2)
                Text("方向").tag(3)
            }
            .pickerStyle(.segmented)
            .padding(.top, 4)
            if tab.wrappedValue == 0 {
                WatchfaceStudioView(onJumpWallpaper: { tab.wrappedValue = 1 })
            } else if tab.wrappedValue == 1 {
                roundSettingsWallpaperTab(onSwitchToStageFace: {
                    WatchfaceStore.shared.activeFace = 0
                    tab.wrappedValue = 0
                })
            } else if tab.wrappedValue == 2 {
                roundSettingsMusicTab
            } else {
                roundSettingsOrientBrightTab
            }
        }
    }

    /// 我的 Tab：顶层分组 + NavigationLink 二级详情；合盖 Cover 只露常用入口
    private func settingsTabContent(coverCompact: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionTitle("我的", subtitle: coverCompact ? "常用" : "通用 · 语音 · 关于")
            if coverCompact {
                appearanceCard
                NavigationLink(destination: secondaryPage(title: "电量管理") {
                    BatteryManageView()
                }) {
                    HStack {
                        Image(systemName: "battery.100")
                            .foregroundColor(AppTheme.accent)
                            .frame(width: 28)
                        Text("电量管理").foregroundColor(AppTheme.text).font(.body.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(AppTheme.sub.opacity(0.7))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .background(RoundedRectangle(cornerRadius: 18).fill(AppTheme.card))
                }
                .buttonStyle(.plain)
                Text("展开内屏可进入完整「语音 / 关于」分组")
                    .font(.caption2)
                    .foregroundColor(AppTheme.sub)
            } else {
                SettingsHubList { item in
                    secondaryPage(title: item.title) {
                        switch item {
                        case .general:
                            appearanceCard
                            duoCard
                            NavigationLink(destination: secondaryPage(title: "电量管理") {
                                BatteryManageView()
                            }) {
                                HStack {
                                    Image(systemName: "battery.100")
                                        .foregroundColor(AppTheme.accent)
                                        .frame(width: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("电量管理").foregroundColor(AppTheme.text).font(.body.weight(.semibold))
                                        Text("省电 · 折线 · 低电提示").font(.caption).foregroundColor(AppTheme.sub)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(AppTheme.sub.opacity(0.7))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 14)
                                .background(RoundedRectangle(cornerRadius: 18).fill(AppTheme.card))
                            }
                            .buttonStyle(.plain)
                            keyCard
                            extLightCard
                        case .voice:
                            voiceCard
                            Text(weather.detail).foregroundColor(Self.sub)
                        case .about:
                            CardView {
                                Text("关于").foregroundColor(AppTheme.text).bold()
                                Text(APP_VERSION).font(.footnote).foregroundColor(AppTheme.sub)
                                Text("圆屏导航 · 冷淡科技壳 · Draft field pack")
                                    .font(.caption).foregroundColor(AppTheme.sub)
                            }
                            debugCard
                            // 调试展开后可发 TPMS 测试帧（生产圆屏 Tab 已隐藏）
                            if showDebug {
                                DeviceTpmsSection(showTestFrame: true)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 统一二级页：系统导航栏 + 侧滑返回 + 短 push/pop 动画
    private func secondaryPage<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                content()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 128)
        }
        .background(AppTheme.bg.ignoresSafeArea())
        .navigationBarHidden(false)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .background(InteractivePopEnabler())
    }

    /// 分段选项卡去灰边：用填充区分选中，不描边
    private func softenSegmentedChrome() {
        let app = UISegmentedControl.appearance()
        app.selectedSegmentTintColor = UIColor { t in
            t.userInterfaceStyle == .dark
                ? UIColor(red: 0.039, green: 0.518, blue: 1.000, alpha: 0.28)
                : UIColor(red: 0.000, green: 0.478, blue: 1.000, alpha: 0.16)
        }
        app.backgroundColor = UIColor { t in
            t.userInterfaceStyle == .dark
                ? UIColor(red: 0.173, green: 0.173, blue: 0.180, alpha: 1)
                : UIColor(red: 0.949, green: 0.949, blue: 0.969, alpha: 1)
        }
        app.setDividerImage(UIImage(), forLeftSegmentState: .normal, rightSegmentState: .normal, barMetrics: .default)
        app.setTitleTextAttributes([.foregroundColor: UIColor.label], for: .normal)
        app.setTitleTextAttributes([.foregroundColor: UIColor.label], for: .selected)
    }

    private func sectionTitle(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 28, weight: .heavy, design: .rounded))
                .foregroundColor(AppTheme.text)
            Text(subtitle).font(.caption).foregroundColor(ContentView.sub)
        }
        .padding(.top, 8)
    }

    // MARK: 顶卡统一 Hero 品牌带（0.16.2.247 方案 A：竞速斜切双色 MOTONAV + 玻璃徽标 + 单行主标题）
    private func navHeroHeader(overseas: Bool, dark: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                HStack(spacing: 0) {
                    Text("MOTO")
                        .font(.system(size: 20, weight: .black, design: .default))
                        .italic()
                        .foregroundColor(AppTheme.text)
                    Text("NAV")
                        .font(.system(size: 20, weight: .black, design: .default))
                        .italic()
                        .foregroundStyle(
                            LinearGradient(
                                colors: [AppTheme.accent, AppTheme.cyan],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .padding(.trailing, 2)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)

                if overseas {
                    HStack(spacing: 3.5) {
                        Image(systemName: "globe")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("OVERSEAS")
                            .font(.system(size: 9.5, weight: .bold))
                            .tracking(1.2)
                    }
                    .foregroundColor(dark ? Color(red: 0.45, green: 0.90, blue: 0.98) : Color(red: 0.02, green: 0.50, blue: 0.72))
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(
                        Capsule().fill(
                            LinearGradient(
                                colors: [Color.indigo.opacity(dark ? 0.28 : 0.12), AppTheme.cyan.opacity(dark ? 0.18 : 0.10)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                    )
                    .overlay(
                        Capsule().stroke(
                            LinearGradient(
                                colors: [Color.purple.opacity(dark ? 0.65 : 0.42), AppTheme.cyan.opacity(dark ? 0.75 : 0.55)],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            lineWidth: 0.9
                        )
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                } else {
                    Text("CHINA")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(1.5)
                        .foregroundColor(dark ? Color(red: 0.48, green: 0.75, blue: 1.0) : AppTheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(AppTheme.accent.opacity(dark ? 0.16 : 0.11)))
                        .overlay(Capsule().stroke(AppTheme.accent.opacity(dark ? 0.55 : 0.40), lineWidth: 0.9))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .accessibilityHidden(true)

            Text("今天，骑向哪里？")
                .font(.system(size: 24, weight: .bold))
                .foregroundColor(AppTheme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .padding(.trailing, 102)
        .frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(overseas ? "MOTONAV 海外。今天，骑向哪里？" : "MOTONAV 国内。今天，骑向哪里？")
    }

    /// 清晰圆设备（DevicePuckHero）置于卡面右上：与 navHeroHeader 高度等比对齐；
    /// 保留零尺寸守卫，避免布局中间态触发 GeometryReader 递归。
    private func loomingHomeCardFace(dark: Bool) -> some View {
        GeometryReader { geo in
            // 布局中间态可能给出 0 尺寸；守卫避免 mask/几何递归（0.16.2.125 闪退根因）
            let w = geo.size.width
            let h = geo.size.height
            let safe = w > 1 && h > 1 && w.isFinite && h.isFinite
            // 与顶卡内 VStack 对齐：padding 16 + hero 82 + spacing 12 → 下方芯片行顶 110
            let contentPad: CGFloat = 16
            let topInset: CGFloat = safe ? 10 : 0
            let deviceH: CGFloat = safe ? min(max(0, h - topInset - 12), 88) : 0
            let deviceW = deviceH * (820.0 / 910.0)
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(ContentView.card)

                if deviceH > 0 {
                    Image("DevicePuckHero")
                        .resizable()
                        .scaledToFit()
                        .frame(width: deviceW, height: deviceH)
                        .padding(.trailing, contentPad + 4)
                        .padding(.top, topInset)
                        .allowsHitTesting(false)
                }

                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                ContentView.bg.opacity(dark ? 0.35 : 0.22),
                                ContentView.bg.opacity(0.06),
                                ContentView.bg.opacity(dark ? 0.28 : 0.18)
                            ],
                            startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1.2)
                    .blendMode(.plusLighter)
                    .allowsHitTesting(false)
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: 标题
    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("导航")
                .font(.system(size: 34, weight: .heavy, design: .default))
                .foregroundColor(AppTheme.text)
            Text("圆屏导航 · \(APP_VERSION)").font(.caption).foregroundColor(ContentView.sub)
        }
        .padding(.top, 8)
    }

    // MARK: 圆屏状态
    private var statusCard: some View {
        CardView {
            HStack {
                Circle().fill(ble.isReady ? Color.green : Color.orange).frame(width: 10, height: 10)
                Text("圆屏").foregroundColor(AppTheme.text).bold()
                Spacer()
                GlassChip(title: ble.isReady ? "断开" : "连接",
                          icon: ble.isReady ? "bolt.slash" : "bolt.fill",
                          tint: ble.isReady ? nil : Self.cyan) {
                    if ble.isReady {
                        ble.disconnect()
                    } else {
                        // 每次连接（含断开后再连）都弹 AirPods 式动画
                        connectAnim.connectManually()
                    }
                }
            }
            Text(ble.status).font(.footnote).foregroundColor(ContentView.sub)
            // iOS v0.6 圆屏画小地图时每 2 秒回报一次帧率
            if ble.isReady, Date().timeIntervalSince(ble.statAt) < 10, !ble.screenFps.isEmpty {
                Text("小地图 \(ble.screenFps) 帧/秒").font(.footnote).foregroundColor(ContentView.sub)
            }
            if navi.navigating {
                Text("导航中：\(navi.uiDir) \(navi.uiDist) 米 · \(navi.uiSpeed) km/h").font(.footnote).foregroundColor(ContentView.cyan)
                if navi.uiRemainM > 0 {
                    Text("剩余 \(NaviBridge.distText(navi.uiRemainM)) · 约 \(NaviBridge.durText(navi.uiRemainS)) · \(ContentView.etaText(navi.uiRemainS)) 到达")
                        .font(.footnote).foregroundColor(AppTheme.text)
                }
                GlassChip(title: "回到导航画面", icon: "arrow.triangle.turn.up.right.circle", tint: ContentView.pink, compact: true) { showNavi = true }
            }
            Text("小地图：\(map.shortStatus) · 高德 · \(Settings.themeName(settings.theme))")
                .font(.caption).foregroundColor(ContentView.sub)
        }
    }

    // MARK: 合并顶卡（若隐若现圆设备 + 搜索/规划；无「去哪儿」标题）
    // 0.16.2.120 / FO-285：hero 收紧后搜索/粘贴/规划/footer 整体上移（卡内间距略收）
    // 0.16.2.122 / FO-287：MOTONAV 加大；换屏历史保留
    // 0.16.2.123 / FO-289：若隐若现羽化圆设备溶入卡面；卡高保持 ~898；非 soft-fog
    // 0.16.2.125 / FO-291：正圆≤搜索行、再右移；修 mask/几何闪退；卡高/选项卡底不变
    // 0.16.2.126 / FO-292：设备改右上红圈位（直径≈文案带、在搜索之上）；卡高/选项卡底不变
    // MARK: - 首页导航区域切换（新架构）
    private var homeRegionPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("导航区域", selection: Binding(
                get: { settings.overseasNav },
                set: { v in
                    settings.overseasNav = v
                    ovInvalidatePlan()
                    ovStart = nil; ovStartName = "我的位置"; ovVias = []; ovEnd = nil
                    ovMsg = ""; ovPicking = 0
                    pickingStart = false; addingVia = false
                    query = ""; search.clear(); hideKeyboard()
                }
            )) {
                Text("国内导航").tag(false)
                Text("海外导航").tag(true)
            }
            .pickerStyle(.segmented)
        }
    }

    /// 首页顶卡：国内/海外统一 0.16.2.247 视觉体系
    private func homeTopCard(coverCompact: Bool = false) -> AnyView {
        if settings.overseasNav {
            return AnyView(overseasHomeCard(coverCompact: coverCompact))
        } else {
            return AnyView(mergedHomeCard(coverCompact: coverCompact))
        }
    }

    // MARK: - 通用终点收藏胶囊 & 路线节点辅助控件（国内/海外共用）
    private func navFavoriteButton(place: SearchService.Place, overseas: Bool) -> some View {
        let saved = favorites.contains(lat: place.lat, lng: place.lng)
        return Button {
            favorites.toggle(place, overseas: overseas)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: saved ? "star.fill" : "star")
                    .font(.system(size: 11, weight: .semibold))
                Text(saved ? "已收藏" : "收藏")
                    .font(.caption.weight(.semibold))
            }
            .foregroundColor(saved ? Color(red: 1.0, green: 0.78, blue: 0.16) : ContentView.sub)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(saved ? Color.orange.opacity(0.18) : AppTheme.secondaryFill))
            .overlay(Capsule().stroke(saved ? Color.orange.opacity(0.45) : Color.clear, lineWidth: 0.8))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(saved ? "取消收藏 \(place.name)" : "收藏 \(place.name)")
    }

    /// 左侧纵向节点圆点 + 上下虚线轨（绿起点 / 青途经 / 红终点）
    private func navNodeDot(color: Color, showTop: Bool, showBottom: Bool) -> some View {
        VStack(spacing: 2) {
            VStack(spacing: 2.5) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(showTop ? ContentView.sub.opacity(0.45) : Color.clear).frame(width: 2, height: 2)
                }
            }
            Circle().fill(color).frame(width: 10, height: 10)
            VStack(spacing: 2.5) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(showBottom ? ContentView.sub.opacity(0.45) : Color.clear).frame(width: 2, height: 2)
                }
            }
        }
        .frame(width: 18)
    }

    /// 单个途经点行（国内/海外共用）
    private func navViaRow(index: Int, name: String, disabled: Bool, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            navNodeDot(color: ContentView.cyan, showTop: true, showBottom: true)
            VStack(alignment: .leading, spacing: 1) {
                Text("途经 \(index + 1)")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(ContentView.cyan)
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(AppTheme.text)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(ContentView.sub)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(AppTheme.secondaryFill))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .accessibilityLabel("移除途经点 \(name)")
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
    }

    /// 起点右侧交换按钮（国内/海外共用）
    private func navSwapButton(disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(AppTheme.accent)
                .frame(width: 34, height: 34)
                .background(Circle().fill(ContentView.card))
                .overlay(Circle().stroke(AppTheme.stroke.opacity(0.55), lineWidth: 1))
                .frame(width: AppTheme.minTouch, height: AppTheme.minTouch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .accessibilityLabel("交换起点和终点")
    }

    // MARK: - 首页海外导航卡片（独立于高德 navi 状态）
    // 0.16.2.247：统一方案 A Hero + 起终点/途经点容器（最多 3 个）+ 终点一键收藏 + 竖排路线方案卡
    private func overseasHomeCard(coverCompact: Bool = false) -> some View {
        let dark = settings.appearance == 2 || (settings.appearance == 0 && colorScheme == .dark)
        return ZStack(alignment: .topLeading) {
            loomingHomeCardFace(dark: dark)
            VStack(alignment: .leading, spacing: AppTheme.spaceM) {
                // Hero（方案 A）
                navHeroHeader(overseas: true, dark: dark)

                // 数据源切换：Apple 地图 / Google 地图
                HStack(spacing: 8) {
                    ForEach([OverseasProvider.apple, OverseasProvider.google], id: \.rawValue) { provider in
                        let selected = settings.overseasProvider == provider
                        Button {
                            guard !selected else { return }
                            settings.setOverseasProvider(provider)
                            ovInvalidatePlan()
                            ovMsg = ""
                            search.clear()
                        } label: {
                            Text(provider.label)
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(selected ? Color.white : AppTheme.text)
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .background(Capsule().fill(selected ? AppTheme.accent : AppTheme.secondaryFill))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("数据源 \(provider.label)")
                        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                    }
                }

                // 统一 起点 → 途经点(0~3) → 终点 容器（含起点交换钮、途经点删除钮、终点收藏星标）
                VStack(spacing: 0) {
                    // 起点行
                    HStack(spacing: 0) {
                        Button {
                            ovPicking = (ovPicking == 1 ? 0 : 1)
                            query = ""; search.clear(); hideKeyboard()
                        } label: {
                            HStack(spacing: 10) {
                                navNodeDot(color: AppTheme.green, showTop: false, showBottom: true)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("起点")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundColor(ovPicking == 1 ? AppTheme.accent : ContentView.sub)
                                    Text(ovStartName)
                                        .font(.body.weight(.semibold))
                                        .foregroundColor(AppTheme.text)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                if ovPicking == 1 {
                                    Text("选择中").font(.caption.weight(.semibold)).foregroundColor(AppTheme.accent)
                                }
                            }
                            .padding(.leading, 14)
                            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(ovBusy)
                        .accessibilityLabel("起点，\(ovStartName)")

                        navSwapButton(disabled: ovBusy) { ovSwapEndpoints() }
                            .padding(.trailing, 4)
                    }
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                            .fill(ovPicking == 1 ? AppTheme.accentSoft : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                            .stroke(ovPicking == 1 ? AppTheme.accent : Color.clear, lineWidth: 1.8)
                    )

                    // 途经点列表
                    ForEach(ovVias.indices, id: \.self) { idx in
                        Divider().padding(.leading, 42)
                        navViaRow(index: idx, name: ovVias[idx].name, disabled: ovBusy) {
                            ovVias.remove(at: idx)
                            ovInvalidatePlan()
                        }
                    }

                    Divider().padding(.leading, 42)

                    // 终点行 + 内联收藏按钮
                    HStack(spacing: 6) {
                        Button {
                            ovPicking = (ovPicking == 2 ? 0 : 2)
                            query = ""; search.clear(); hideKeyboard()
                        } label: {
                            HStack(spacing: 10) {
                                navNodeDot(color: AppTheme.red, showTop: true, showBottom: false)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("终点")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundColor(ovPicking == 2 ? AppTheme.accent : ContentView.sub)
                                    Text(ovEnd?.name ?? "搜索目的地")
                                        .font(.body.weight(.semibold))
                                        .foregroundColor(ovEnd == nil ? ContentView.sub : AppTheme.text)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                if ovPicking == 2 {
                                    Text("选择中").font(.caption.weight(.semibold)).foregroundColor(AppTheme.accent)
                                }
                            }
                            .padding(.leading, 14)
                            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(ovBusy)
                        .accessibilityLabel("终点，\(ovEnd?.name ?? "未选择")")

                        if let end = ovEnd {
                            navFavoriteButton(
                                place: SearchService.Place(name: end.name, address: "", lat: end.lat, lng: end.lng),
                                overseas: true
                            )
                            .padding(.trailing, 10)
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                            .fill(ovPicking == 2 ? AppTheme.accentSoft : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                            .stroke(ovPicking == 2 ? AppTheme.accent : Color.clear, lineWidth: 1.8)
                    )
                }
                .background(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                    .fill(AppTheme.sunken))
                .overlay(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                    .stroke(AppTheme.stroke.opacity(0.5), lineWidth: 1))

                // 途经点 & 起点快捷条
                HStack(spacing: 8) {
                    GlassChip(
                        title: ovPicking == 3 ? "取消添加途经点" : "+ 添加途经点 (\(ovVias.count)/3)",
                        icon: ovPicking == 3 ? "xmark" : nil,
                        tint: ovPicking == 3 ? nil : ContentView.cyan,
                        foreground: ovPicking == 3 ? ContentView.sub : ContentView.cyan,
                        enabled: !ovBusy && (ovPicking == 3 || ovVias.count < 3),
                        compact: true
                    ) {
                        ovPicking = (ovPicking == 3 ? 0 : 3)
                        query = ""; search.clear(); hideKeyboard()
                    }
                    if !ovVias.isEmpty {
                        GlassChip(title: "清空途经", foreground: ContentView.sub, enabled: !ovBusy, compact: true) {
                            ovVias.removeAll()
                            ovInvalidatePlan()
                        }
                    }
                    Spacer(minLength: 0)
                    if ovStart != nil {
                        GlassChip(title: "用当前位置", icon: "location", tint: AppTheme.accent, foreground: AppTheme.accent, enabled: !ovBusy, compact: true) {
                            ovStart = nil; ovStartName = "我的位置"
                            ovInvalidatePlan()
                        }
                    }
                }

                if ovPicking == 1 {
                    Text("在下方搜索或从历史/收藏中选一个地点作为起点")
                        .font(.caption).foregroundColor(AppTheme.warningText)
                } else if ovPicking == 3 {
                    Text("在下方搜索或从历史/收藏中选一个途经点（最多 3 个，按顺序经过）")
                        .font(.caption).foregroundColor(ContentView.cyan)
                }

                // 搜索框（复用 SearchService，海外态自动走 Apple/Google）
                HStack(spacing: 10) {
                    TextField(
                        ovPicking == 1 ? "搜索起点" : (ovPicking == 3 ? "搜索途经点（如景点、加油站）" : "搜索目的地、途经点或地址"),
                        text: $query
                    )
                    .textFieldStyle(.plain).padding(12)
                    .frame(minHeight: 46)
                    .background(RoundedRectangle(cornerRadius: AppTheme.radiusControl).fill(AppTheme.sunken))
                    .foregroundColor(AppTheme.text)
                    .submitLabel(.search)
                    .onSubmit { search.search(query) }
                    .onChange(of: query) { if $0.isEmpty { search.clear() } }
                    .disabled(ovBusy)
                    GlassButton(title: "搜索", icon: "magnifyingglass", style: .tinted, tint: Self.pink, compact: true) {
                        hideKeyboard(); search.search(query)
                    }
                }
                if !search.status.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle").foregroundColor(AppTheme.warningText)
                        Text(search.status).font(.footnote).foregroundColor(AppTheme.warningText)
                    }
                    .accessibilityElement(children: .combine)
                }
                // 搜索空状态（UI-10）：图标 + 引导 + 示例 chip
                if search.results.isEmpty, !query.isEmpty, search.status.isEmpty {
                    VStack(alignment: .leading, spacing: AppTheme.spaceS) {
                        Label("没找到，试试带城市名", systemImage: "magnifyingglass")
                            .font(.footnote).foregroundColor(ContentView.sub)
                        HStack(spacing: AppTheme.spaceS) {
                            ForEach(["东京 银座", "京都站", "首尔 明洞"], id: \.self) { example in
                                GlassChip(title: example, compact: true) {
                                    query = example
                                    search.search(example)
                                }
                            }
                        }
                    }
                }
                ForEach(search.results.prefix(8)) { p in
                    Button { ovPickPlace(p) } label: {
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).foregroundColor(AppTheme.text)
                                Text(p.address).font(.caption).foregroundColor(ContentView.sub).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if let d = distanceTo(p) { Text(d).font(.caption).foregroundColor(ContentView.cyan) }
                        }
                        .frame(maxWidth: .infinity, minHeight: AppTheme.minTouch, alignment: .leading)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(p.name)，\(p.address)")
                    Divider().background(ContentView.stroke.opacity(0.5))
                }

                // 偏好开关纵向列表行（UI-5）：图标 + 标题 + 副标题 + Switch，行高 ≥52
                VStack(spacing: 0) {
                    ovPreferenceRow(icon: "arrow.triangle.branch", tint: AppTheme.accent,
                                    title: "不走高速", subtitle: "优先地面道路",
                                    isOn: $settings.avoidHighway)
                    Divider().padding(.leading, 52)
                    ovPreferenceRow(icon: "banknote", tint: AppTheme.amber,
                                    title: "不走收费路", subtitle: "避开收费站与收费路段",
                                    isOn: $settings.avoidTolls)
                    if settings.overseasProvider == .google {
                        Divider().padding(.leading, 52)
                        ovPreferenceRow(icon: "gauge", tint: AppTheme.green,
                                        title: "摩托车路线", subtitle: "不支持的地区自动改驾车",
                                        isOn: $settings.overseasTwoWheeler)
                    }
                }
                .background(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                    .fill(AppTheme.sunken))

                // 规划按钮（UI-4/10）：街景已移到方案下方，不再顶走按钮；
                // 规划中按钮内 ProgressView 且禁用起终点框
                Button {
                    planOverseas()
                } label: {
                    HStack(spacing: 8) {
                        if ovBusy { ProgressView().tint(.white) }
                        Image(systemName: "map")
                        Text(ovBusy ? "规划中…" : "规划海外路线")
                    }
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Capsule().fill(Self.pink))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(ovBusy || ovEnd == nil)
                .opacity(ovBusy || ovEnd == nil ? 0.45 : 1)
                .accessibilityLabel(ovBusy ? "正在规划海外路线" : "规划海外路线")
                if !ovMsg.isEmpty { Text(ovMsg).font(.footnote).foregroundColor(ContentView.sub) }

                // 规划完先看地图预览，再选方案
                if ovRoutes.indices.contains(ovSelected) {
                    OverseasMotorMap(route: ovRoutes[ovSelected], position: nil, overview: true)
                        .frame(height: 230)
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous)
                            .stroke(ContentView.stroke.opacity(0.5), lineWidth: 1))
                }

                // 方案列表（UI-3）：选中态 accentSoft 底 + 2pt 描边，行高 ≥64 整行可点
                if !ovRoutes.isEmpty {
                    Text("已找到 \(ovRoutes.count) 条路线").font(.caption).foregroundColor(ContentView.sub)
                    ForEach(ovRoutes.indices, id: \.self) { i in
                        let selected = i == ovSelected
                        Button { ovSelected = i } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 22))
                                    .foregroundColor(selected ? AppTheme.accent : ContentView.sub)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(NaviBridge.durText(ovRoutes[i].seconds))
                                            .font(.headline).foregroundColor(AppTheme.text)
                                            .monospacedDigit()
                                        if i == 0 {
                                            Text("推荐")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundColor(AppTheme.warningText)
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Capsule().fill(Color.orange.opacity(0.16)))
                                        }
                                        if ovRoutes[i].hasTolls {
                                            Text("含收费")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundColor(AppTheme.warningText)
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Capsule().fill(Color.orange.opacity(0.16)))
                                        }
                                        if !ovRoutes[i].trafficSegments.isEmpty {
                                            Text("实时路况")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundColor(ContentView.cyan)
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Capsule().fill(ContentView.cyan.opacity(0.16)))
                                        }
                                    }
                                    let kmText = String(format: "%.1f 公里", (ovRoutes[i].cum.last ?? 0) / 1000)
                                    Text(ovRoutes[i].routeName.isEmpty ? kmText : "\(kmText) · \(ovRoutes[i].routeName)")
                                        .font(.caption).foregroundColor(ContentView.sub)
                                        .lineLimit(1).monospacedDigit()
                                    if let adv = ovRoutes[i].advisories.first, !adv.isEmpty {
                                        HStack(spacing: 4) {
                                            Image(systemName: "exclamationmark.triangle.fill")
                                                .font(.caption2).foregroundColor(AppTheme.warningText)
                                            Text(adv).font(.caption).foregroundColor(AppTheme.warningText)
                                                .lineLimit(2)
                                        }
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                                .fill(selected ? AppTheme.accentSoft : AppTheme.sunken))
                            .overlay(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                                .stroke(selected ? AppTheme.accent : Color.clear, lineWidth: 2))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("方案 \(i + 1)，\(NaviBridge.durText(ovRoutes[i].seconds))，\(String(format: "%.1f 公里", (ovRoutes[i].cum.last ?? 0) / 1000))\(selected ? "，已选中" : "")")
                        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                    }
                    // 开始导航按钮固定在方案列表正下方
                    HStack(spacing: 12) {
                        GlassButton(title: "开始导航", icon: "location.fill", style: .prominent, tint: Self.pink) {
                            ovStartNav(simulate: false)
                        }
                        GlassButton(title: "模拟导航", icon: "play.fill", style: .tinted, tint: AppTheme.accent) {
                            ovStartNav(simulate: true)
                        }
                    }
                }

                // 街景移到方案下方（UI-4）：加载/失败高度变化不再顶走规划与开始按钮
                if let end = ovEnd {
                    OverseasLookAroundCard(lat: end.lat, lng: end.lng, name: end.name)
                }

                // 海外「最近去过」放在下方，不顶走规划与地图
                if search.results.isEmpty && history.placesOV.isEmpty && ovEnd == nil {
                    Label("选一个海外目的地开始规划，选过的地点会出现在这里", systemImage: "clock.arrow.circlepath")
                        .font(.footnote).foregroundColor(ContentView.sub)
                }
                if search.results.isEmpty && !history.placesOV.isEmpty {
                    Text(ovPicking == 3 ? "从最近去过里选途经点" : (ovPicking == 1 ? "从最近去过里选起点" : "最近去过"))
                        .font(.caption).foregroundColor(ContentView.sub).padding(.top, 4)
                    ForEach(history.placesOV.prefix(6)) { p in
                        Button { ovPickPlace(p) } label: {
                            HStack(alignment: .center, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.name).foregroundColor(AppTheme.text)
                                    if !p.address.isEmpty { Text(p.address).font(.caption).foregroundColor(ContentView.sub).lineLimit(1) }
                                }
                                Spacer(minLength: 4)
                                if let d = distanceTo(p) { Text(d).font(.caption).foregroundColor(ContentView.cyan) }
                            }
                            .frame(maxWidth: .infinity, minHeight: AppTheme.minTouch, alignment: .leading)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("最近去过 \(p.name)")
                        Divider().background(ContentView.stroke.opacity(0.5))
                    }
                    GlassChip(title: "清除记录", foreground: ContentView.sub, compact: true) { history.clear() }
                }
            }
            .padding(AppTheme.spaceL)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// 交换起终点（UI-2）：起点为当前定位时交换后终点变当前定位需先有定位，
    /// 0.16.2.247：交换同时反转途经点顺序。
    private func ovSwapEndpoints() {
        guard let end = ovEnd else { ovMsg = "先选择终点再交换"; return }
        if let start = ovStart {
            ovStart = end; ovStartName = end.name
            ovEnd = start
        } else if let loc = LocationService.shared.location,
                  abs(loc.timestamp.timeIntervalSinceNow) < 60 {
            ovStart = end; ovStartName = end.name
            ovEnd = MotorPoint(lat: loc.coordinate.latitude, lng: loc.coordinate.longitude, name: "我的位置")
        } else {
            ovMsg = "当前位置尚未就绪，无法交换（起点是当前定位）"
            LocationService.shared.start()
            return
        }
        ovVias.reverse()
        ovPicking = 0
        ovInvalidatePlan()
        ovMsg = ""
    }

    /// 偏好开关列表行（UI-5）
    private func ovPreferenceRow(icon: String, tint: Color, title: String, subtitle: String,
                                 isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(tint)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(0.14)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.semibold)).foregroundColor(AppTheme.text)
                Text(subtitle).font(.caption).foregroundColor(ContentView.sub)
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .tint(AppTheme.green)
                .accessibilityLabel(title)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 52)
    }

    /// 0.16.2.220（H6）：起终点/区域/数据源变化时作废在途规划，
    /// 旧 Task 完成不许覆盖新状态（旧版会出现「终点是 B、路线去 A」）。
    private func ovInvalidatePlan(clearRoutes: Bool = true) {
        ovPlanGeneration += 1
        ovPlanTask?.cancel()
        ovPlanTask = nil
        ovBusy = false
        if clearRoutes { ovRoutes = []; ovSelected = 0 }
    }

    private func ovPickPlace(_ p: SearchService.Place) {
        let mp = MotorPoint(lat: p.lat, lng: p.lng, name: p.name)
        if ovPicking == 1 {
            ovStart = mp; ovStartName = p.name
        } else if ovPicking == 3 {
            if ovVias.count < 3 { ovVias.append(mp) }
        } else {
            ovEnd = mp
        }
        ovPicking = 0; query = ""; search.clear(); hideKeyboard()
        ovInvalidatePlan()
        ovMsg = ""
        History.shared.add(p)
    }

    private func planOverseas() {
        guard let end = ovEnd else { ovMsg = "请先选择目的地"; return }
        let start: MotorPoint
        if let s = ovStart { start = s }
        else if let loc = LocationService.shared.location,
                loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 100,
                abs(loc.timestamp.timeIntervalSinceNow) < 15 {
            // 0.16.2.220（H6）：起点定位加新鲜度检查，不用几公里外的旧缓存算路
            start = MotorPoint(lat: loc.coordinate.latitude, lng: loc.coordinate.longitude, name: "我的位置")
        } else { ovMsg = "当前位置尚未就绪，请等待定位或搜索选择起点"; LocationService.shared.start(); return }
        ovInvalidatePlan()
        let generation = ovPlanGeneration
        ovBusy = true
        ovMsg = ovVias.isEmpty ? "正在规划海外路线…" : "正在规划海外路线（途经 \(ovVias.count) 个地方）…"
        let req = MotorRequest(start: start, end: end, vias: ovVias)
        ovPlanTask = Task { @MainActor in
            defer { if ovPlanGeneration == generation { ovPlanTask = nil } }
            do {
                let rs = try await MotorRoutes.load(req)
                guard ovPlanGeneration == generation, !Task.isCancelled else { return }
                ovRoutes = rs; ovSelected = 0
                ovMsg = rs.isEmpty ? "未找到路线，换个目的地试试" : "选一条路线开始导航"
            } catch {
                guard ovPlanGeneration == generation, !Task.isCancelled else { return }
                if !(error is CancellationError) { ovMsg = error.localizedDescription }
            }
            if ovPlanGeneration == generation { ovBusy = false }
        }
    }

    private func ovStartNav(simulate: Bool) {
        guard ovRoutes.indices.contains(ovSelected) else { return }
        let route = ovRoutes[ovSelected]
        webMotorForFitness = false
        independent.start(route, simulate: simulate)
        showWebMotor = true
    }

    /// 0.16.2.247：国内起终点一键交换（自动反转途经点并重规划）
    private func cnSwapEndpoints() {
        guard !navi.navigating else { shareStatus = "导航仍在运行，无法交换起终点"; return }
        guard let d = dest else { shareStatus = "先选择目的地再交换"; return }
        if let newDest = navi.swapEndpoints(destLat: d.lat, destLng: d.lng, destName: d.name) {
            dest = newDest
            query = ""
            pickingStart = false
            addingVia = false
            shareStatus = ""
        } else {
            shareStatus = "当前位置尚未就绪，无法交换（起点是当前定位）"
            LocationService.shared.start()
        }
    }

    // MARK: - 首页国内导航卡片（0.16.2.247：全面对齐海外导航 UI 视觉与交互架构）
    private func mergedHomeCard(coverCompact: Bool = false) -> some View {
        let dark = settings.appearance == 2 || (settings.appearance == 0 && colorScheme == .dark)
        return ZStack(alignment: .topLeading) {
            loomingHomeCardFace(dark: dark)

            VStack(alignment: .leading, spacing: AppTheme.spaceM) {
                // Hero（方案 A：与海外完全同构）
                navHeroHeader(overseas: false, dark: dark)

                // 模式 & 分享芯片行（合盖外屏保留精简单 CTA）
                if coverCompact {
                    Button {
                        if !independent.running { independent.arrived = false }
                        webMotorForFitness = false
                        independentMode = .motorcycle
                        showWebMotor = true
                    } label: {
                        Text("规划路线")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(Capsule().fill(AppTheme.accent))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: "car.fill")
                                .font(.caption.weight(.semibold))
                            Text("高德驾车")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 11)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(AppTheme.accent))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                        Button {
                            if !independent.running { independent.arrived = false }
                            webMotorForFitness = false
                            independentMode = .motorcycle
                            showWebMotor = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "bicycle")
                                    .font(.caption.weight(.semibold))
                                Text("摩托/非机动车")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundColor(AppTheme.text)
                            .padding(.horizontal, 11)
                            .frame(minHeight: 34)
                            .background(Capsule().fill(AppTheme.secondaryFill))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                        Spacer(minLength: 0)

                        Button { pasteShare() } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.on.clipboard")
                                    .font(.caption.weight(.semibold))
                                Text(shareBusy ? "读取中…" : "粘贴分享")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundColor(dark ? ContentView.cyan : AppTheme.accent)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 34)
                            .background(Capsule().fill((dark ? ContentView.cyan : AppTheme.accent).opacity(0.15)))
                            .overlay(Capsule().stroke((dark ? ContentView.cyan : AppTheme.accent).opacity(0.35), lineWidth: 0.8))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(shareBusy)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .accessibilityLabel(shareBusy ? "正在读取分享的路线" : "粘贴高德分享的路线")
                    }
                }

                // 统一 起点 → 途经点(0~3) → 终点 容器（与海外版 1:1 对齐）
                VStack(spacing: 0) {
                    // 起点行 + 交换钮
                    HStack(spacing: 0) {
                        Button {
                            pickingStart.toggle()
                            if pickingStart { addingVia = false }
                            query = ""; search.clear(); hideKeyboard()
                        } label: {
                            HStack(spacing: 10) {
                                navNodeDot(color: AppTheme.green, showTop: false, showBottom: true)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("起点")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundColor(pickingStart ? AppTheme.accent : ContentView.sub)
                                    Text(navi.manualStartName)
                                        .font(.body.weight(.semibold))
                                        .foregroundColor(AppTheme.text)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                if pickingStart {
                                    Text("选择中").font(.caption.weight(.semibold)).foregroundColor(AppTheme.accent)
                                }
                            }
                            .padding(.leading, 14)
                            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(navi.navigating)
                        .accessibilityLabel("起点，\(navi.manualStartName)")

                        navSwapButton(disabled: navi.navigating || navi.calculating) { cnSwapEndpoints() }
                            .padding(.trailing, 4)
                    }
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                            .fill(pickingStart ? AppTheme.accentSoft : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                            .stroke(pickingStart ? AppTheme.accent : Color.clear, lineWidth: 1.8)
                    )

                    // 途经点列表（非分享路线）
                    if navi.shareRoute == nil {
                        ForEach(navi.vias.indices, id: \.self) { idx in
                            Divider().padding(.leading, 42)
                            navViaRow(index: idx, name: navi.vias[idx].name, disabled: navi.navigating) {
                                navi.removeVia(at: idx)
                            }
                        }
                    }

                    Divider().padding(.leading, 42)

                    // 终点行 + 内联收藏按钮
                    HStack(spacing: 6) {
                        Button {
                            pickingStart = false
                            addingVia = false
                            query = ""; search.clear()
                        } label: {
                            HStack(spacing: 10) {
                                navNodeDot(color: AppTheme.red, showTop: true, showBottom: false)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("终点")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundColor(ContentView.sub)
                                    Text(dest?.name ?? "搜索目的地")
                                        .font(.body.weight(.semibold))
                                        .foregroundColor(dest == nil ? ContentView.sub : AppTheme.text)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                            }
                            .padding(.leading, 14)
                            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(navi.navigating)
                        .accessibilityLabel("终点，\(dest?.name ?? "未选择")")

                        if let d = dest {
                            navFavoriteButton(place: d, overseas: false)
                                .padding(.trailing, 10)
                        }
                    }
                }
                .background(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                    .fill(AppTheme.sunken))
                .overlay(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                    .stroke(AppTheme.stroke.opacity(0.5), lineWidth: 1))

                // 途经点 & 起点/终点快捷条
                if let sr = navi.shareRoute {
                    HStack(spacing: 8) {
                        Text("按高德分享的\(sr.kind)路线（原 \(NaviBridge.distText(Int(sr.total)))）")
                            .font(.caption).foregroundColor(Color.orange)
                        Spacer(minLength: 4)
                        if !navi.navigating {
                            GlassChip(title: "清除", foreground: ContentView.sub, compact: true) {
                                dest = nil; query = ""; addingVia = false; pickingStart = false; shareStatus = ""
                                search.clear(); navi.clearPlan()
                            }
                        }
                    }
                    if !navi.shareMatch.isEmpty {
                        Text(navi.shareMatch).font(.caption).foregroundColor(ContentView.sub)
                    }
                } else {
                    HStack(spacing: 8) {
                        GlassChip(
                            title: addingVia ? "取消添加途经点" : "+ 添加途经点 (\(navi.vias.count)/3)",
                            icon: addingVia ? "xmark" : nil,
                            tint: addingVia ? nil : ContentView.cyan,
                            foreground: addingVia ? ContentView.sub : ContentView.cyan,
                            enabled: !navi.navigating && (addingVia || navi.vias.count < 3),
                            compact: true
                        ) {
                            addingVia.toggle()
                            if addingVia { pickingStart = false }
                            query = ""; search.clear(); hideKeyboard()
                        }
                        if !navi.vias.isEmpty && !navi.navigating {
                            GlassChip(title: "清空途经", foreground: ContentView.sub, compact: true) {
                                navi.clearVias()
                            }
                        }
                        Spacer(minLength: 0)
                        if navi.manualStart != nil && !navi.navigating {
                            GlassChip(title: "用当前位置", icon: "location", tint: AppTheme.accent, foreground: AppTheme.accent, compact: true) {
                                navi.useMyLocationAsStart()
                            }
                        } else if dest != nil && !navi.navigating {
                            GlassChip(title: "换目的地", foreground: ContentView.sub, compact: true) {
                                dest = nil; query = ""; addingVia = false; pickingStart = false; shareStatus = ""
                                search.clear(); navi.clearPlan()
                            }
                        }
                    }
                }

                if pickingStart {
                    Text("在下方搜索或从最近去过/收藏里选起点，选好后自动重规划")
                        .font(.caption).foregroundColor(AppTheme.warningText)
                } else if addingVia {
                    Text("在下方搜索或从最近去过/收藏里选途经点（最多 3 个，按顺序经过）")
                        .font(.caption).foregroundColor(ContentView.cyan)
                }

                // 搜索框
                HStack(spacing: 10) {
                    TextField(
                        pickingStart ? "搜索起点（默认当前位置）" : (addingVia ? "搜索途经点（比如加油站）" : "搜索目的地、途经点或地址"),
                        text: $query
                    )
                    .textFieldStyle(.plain)
                    .padding(12)
                    .frame(minHeight: 46)
                    .background(RoundedRectangle(cornerRadius: AppTheme.radiusControl).fill(AppTheme.sunken))
                    .foregroundColor(AppTheme.text)
                    .submitLabel(.search)
                    .onSubmit { if !needAmapKey() { search.search(query) } }
                    .onChange(of: query) { if $0.isEmpty { search.clear() } }
                    GlassButton(title: "搜索", icon: "magnifyingglass", style: .tinted, tint: Self.pink, compact: true) {
                        hideKeyboard(); if !needAmapKey() { search.search(query) }
                    }
                }
                if !shareStatus.isEmpty { Text(shareStatus).font(.footnote).foregroundColor(ContentView.sub) }
                if !search.status.isEmpty { Text(search.status).font(.footnote).foregroundColor(AppTheme.warningText) }

                // 搜索结果
                ForEach(search.results.prefix(8)) { p in
                    Button { choose(p) } label: {
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).foregroundColor(AppTheme.text)
                                Text(p.address).font(.caption).foregroundColor(ContentView.sub).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if let d = distanceTo(p) { Text(d).font(.caption).foregroundColor(ContentView.cyan) }
                        }
                        .frame(maxWidth: .infinity, minHeight: AppTheme.minTouch, alignment: .leading)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider().background(ContentView.stroke.opacity(0.5))
                }

                // 偏好开关纵向列表（与海外版 1:1 对齐：不走高速 + 不走收费路）
                VStack(spacing: 0) {
                    ovPreferenceRow(icon: "arrow.triangle.branch", tint: AppTheme.accent,
                                    title: "不走高速", subtitle: "优先地面与城市道路",
                                    isOn: $settings.avoidHighway)
                    Divider().padding(.leading, 52)
                    ovPreferenceRow(icon: "banknote", tint: AppTheme.amber,
                                    title: "不走收费路", subtitle: "避开收费站与高速收费",
                                    isOn: $settings.avoidTolls)
                }
                .background(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                    .fill(AppTheme.sunken))
                .onChange(of: settings.avoidHighway) { _ in
                    if !settings.overseasNav && dest != nil { navi.replan() }
                }
                .onChange(of: settings.avoidTolls) { _ in
                    if !settings.overseasNav && dest != nil { navi.replan() }
                }

                // 规划国内路线主按钮（与海外「规划海外路线」1:1 呼应；选点已自动规划，可随时一键重算）
                Button {
                    if !needAmapKey() { navi.replan() }
                } label: {
                    HStack(spacing: 8) {
                        if navi.calculating { ProgressView().tint(.white) }
                        Image(systemName: "map")
                        Text(navi.calculating ? "规划中…" : (navi.routeOptions.isEmpty ? "规划国内路线" : "重新规划路线"))
                    }
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Capsule().fill(Self.pink))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(dest == nil || navi.calculating || navi.navigating)
                .opacity(dest == nil || navi.calculating || navi.navigating ? 0.45 : 1)
                .accessibilityLabel(navi.calculating ? "正在规划国内路线" : "规划国内路线")

                if dest != nil && (navi.calculating || navi.routeOptions.isEmpty) {
                    Text(navi.calculating ? "正在规划路线…" : navi.info)
                        .font(.footnote).foregroundColor(ContentView.sub)
                }

                // 路线地图预览 + 竖排大卡片方案列表 + 开始/模拟导航
                if !navi.routeOptions.isEmpty {
                    RouteMapView(routes: navi.routeOptions, selected: navi.selectedRouteID,
                                 ghost: navi.shareRoute?.pts.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) } ?? [],
                                 dest: navi.destCoord,
                                 vias: navi.vias.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) },
                                 night: settings.paletteNight)
                        .frame(height: 230)
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: AppTheme.radiusCard, style: .continuous)
                            .stroke(ContentView.stroke.opacity(0.5), lineWidth: 1))

                    Text("已找到 \(navi.routeOptions.count) 条路线").font(.caption).foregroundColor(ContentView.sub)

                    ForEach(Array(navi.routeOptions.enumerated()), id: \.element.id) { idx, o in
                        let selected = o.id == navi.selectedRouteID
                        Button { navi.select(routeID: o.id) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 22))
                                    .foregroundColor(selected ? AppTheme.accent : ContentView.sub)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(NaviBridge.durText(o.timeS))
                                            .font(.headline).foregroundColor(AppTheme.text)
                                            .monospacedDigit()
                                        if idx == 0 {
                                            Text("推荐")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundColor(AppTheme.warningText)
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Capsule().fill(Color.orange.opacity(0.16)))
                                        }
                                        if o.lights > 0 {
                                            Text("\(o.lights) 个红绿灯")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundColor(AppTheme.green)
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Capsule().fill(AppTheme.green.opacity(0.15)))
                                        }
                                        if o.toll > 0 {
                                            Text("收费 ¥\(o.toll)")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundColor(AppTheme.warningText)
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Capsule().fill(Color.orange.opacity(0.16)))
                                        }
                                    }
                                    let dist = NaviBridge.distText(o.length)
                                    Text(o.label.isEmpty ? dist : "\(dist) · \(o.label)")
                                        .font(.caption).foregroundColor(ContentView.sub)
                                        .lineLimit(1).monospacedDigit()
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                                .fill(selected ? AppTheme.accentSoft : AppTheme.sunken))
                            .overlay(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                                .stroke(selected ? AppTheme.accent : Color.clear, lineWidth: 2))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("方案 \(idx + 1)，\(NaviBridge.durText(o.timeS))，\(NaviBridge.distText(o.length))\(selected ? "，已选中" : "")")
                        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                    }

                    HStack(spacing: 12) {
                        GlassButton(title: "开始导航", icon: "location.fill", style: .prominent, tint: ContentView.pink, enabled: navi.routeReady) {
                            navi.start(emulate: false); showNavi = true
                        }
                        GlassButton(title: "模拟导航", icon: "play.fill", style: .tinted, tint: AppTheme.accent, enabled: navi.routeReady) {
                            navi.start(emulate: true); showNavi = true
                        }
                    }
                }

                // 最近去过常驻在卡片下方（规划好路线后不消失，也不顶走主控与地图）
                if search.results.isEmpty && !history.placesCN.isEmpty {
                    Text(addingVia ? "从最近去过里选途经点" : (pickingStart ? "从最近去过里选起点" : "最近去过"))
                        .font(.caption).foregroundColor(ContentView.sub).padding(.top, 4)
                    ForEach(history.placesCN.prefix(8)) { p in
                        Button { choose(p) } label: {
                            HStack(alignment: .center, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.name).foregroundColor(AppTheme.text)
                                    if !p.address.isEmpty { Text(p.address).font(.caption).foregroundColor(ContentView.sub).lineLimit(1) }
                                }
                                Spacer(minLength: 4)
                                if let d = distanceTo(p) { Text(d).font(.caption).foregroundColor(ContentView.cyan) }
                            }
                            .frame(maxWidth: .infinity, minHeight: AppTheme.minTouch, alignment: .leading)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().background(ContentView.stroke.opacity(0.5))
                    }
                    GlassChip(title: "清除记录", foreground: ContentView.sub, compact: true) { history.clear() }
                }
            }
            .padding(AppTheme.spaceL)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// 离现在位置的直线距离（搜索结果、最近去过右边显示）
    private func distanceTo(_ p: SearchService.Place) -> String? {
        guard let me = navi.myPosition() else { return nil }
        let d = Int(NaviBridge.distM(me.lat, me.lng, p.lat, p.lng))
        return d >= 1000 ? String(format: "%.1f 公里", Double(d) / 1000) : "\(d) 米"
    }

    /// 剩余秒数 → 到达时间“18:52”
    static func etaText(_ remainS: Int) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        return f.string(from: Date().addingTimeInterval(TimeInterval(remainS)))
    }

    /// 点了搜索结果或最近去过：选目的地，或者（正在选途经点时）加一个途经点
    private func choose(_ p: SearchService.Place) {
        guard !navi.navigating else {shareStatus="导航仍在运行；如需更换目的地，请先结束导航";return}
        guard !WebMotorSession.shared.running else { shareStatus = "请先结束网页导航"; return }
        search.clear()
        hideKeyboard()
        if pickingStart {                              // 0.16.2.182：选起点
            pickingStart = false
            query = ""
            navi.setStart(lat: p.lat, lng: p.lng, name: p.name)
            return
        }
        if addingVia {
            addingVia = false
            query = ""
            navi.addVia(name: p.name, lat: p.lat, lng: p.lng)
            return
        }
        // 海外态走 ovPickPlace（支持起/途经/终点）
        if Settings.shared.overseasNav {
            ovPickPlace(p)
            return
        }
        dest = p
        navi.uiDestName = p.name
        query = ""
        shareStatus = ""
        History.shared.add(p)
        if needAmapKey() { return }
        navi.plan(toLat: p.lat, lng: p.lng)
    }

    /// 0.16.2.112：深色白字实心蓝；浅色软底蓝字（避免蓝字落在被提成实心的蓝底上变空白）
    private var pasteShareRouteButton: some View {
        let pasteDark = settings.appearance == 2
            || (settings.appearance == 0 && colorScheme == .dark)
        return Button { pasteShare() } label: {
            HStack(spacing: 6) {
                Image(systemName: "doc.on.clipboard")
                Text(shareBusy ? "正在读取分享的路线…" : "粘贴高德分享的路线")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(pasteDark ? Color.white : AppTheme.accent)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(Capsule().fill(pasteDark ? AppTheme.accent : AppTheme.accentSoft))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(shareBusy)
        .accessibilityLabel(shareBusy ? "正在读取分享的路线" : "粘贴高德分享的路线")
    }

    private var planNonMotorRouteButton: some View {
        Button {
            if !independent.running { independent.arrived = false }
            webMotorForFitness = false
            independentMode = .motorcycle
            showWebMotor = true
        } label: {
            Text("摩托车/非机动车路线规划")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(AppTheme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(Capsule().fill(AppTheme.secondaryFill))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// 读剪贴板里的高德分享链接，还原路线后按它规划
    private func pasteShare() {
        guard let t = UIPasteboard.general.string, AmapShare.findUrl(t) != nil else {
            shareStatus = "剪贴板里没有高德的分享链接：先在高德里打开路线 → 分享 → 复制链接"
            return
        }
        importShare(t)
    }

    /// 导入高德分享的路线（剪贴板粘贴，或者从高德“分享到 MotoNav”过来）
    private func importShare(_ t: String) {
        guard AmapShare.findUrl(t) != nil else { shareStatus = "分享的内容里没有高德链接"; return }
        if navi.navigating || WebMotorSession.shared.running { shareStatus = "正在导航：先退出导航，再导入分享的路线"; return }
        addingVia = false
        hideKeyboard()
        shareBusy = true
        shareStatus = "正在读取高德分享的路线…"
        DispatchQueue.global(qos: .userInitiated).async {
            let res = Result { try AmapShare.load(t) }
            DispatchQueue.main.async {
                shareBusy = false
                guard !navi.navigating, !WebMotorSession.shared.running else { shareStatus = "导航已开始，请结束后重新导入"; return }
                switch res {
                case .success(let r):
                    shareStatus = "已读取：\(r.kind)路线 \(NaviBridge.distText(r.distance > 0 ? r.distance : Int(r.total)))" +
                        (r.timeS > 0 ? "，约 \(NaviBridge.durText(r.timeS))" : "") +
                        (r.restored ? "" : "（高德没能原样还原，可能和分享的稍有不同）")
                    let name = r.endName.isEmpty ? "分享的目的地" : r.endName
                    dest = SearchService.Place(name: name, address: "高德分享的\(r.kind)路线", lat: r.endLat, lng: r.endLng)
                    History.shared.add(SearchService.Place(name: name, address: "", lat: r.endLat, lng: r.endLng), overseas: false)   // 高德分享必为国内
                    query = name
                    search.clear()
                    if r.kind == "自行车" {
                        navi.clearPlan()
                        WebMotorSession.shared.route = MotorRoutes.fromShare(r)
                        webMotorForFitness = false
                        independentMode = .bicycle
                        showWebMotor = true
                    } else if !needAmapKey() { navi.plan(toLat: r.endLat, lng: r.endLng, share: r) }
                case .failure(let e):
                    shareStatus = "读取失败：\(e.localizedDescription)"
                }
            }
        }
    }

    // MARK: 巡航
    private var cruiseCard: some View {
        CardView {
            HStack {
                Text("巡航模式").foregroundColor(AppTheme.text).bold()
                Spacer()
                if navi.cruising { Text("进行中 · \(navi.uiSpeed) km/h").font(.caption).foregroundColor(ContentView.cyan) }
            }
            Text("不设目的地：提醒测速、电子眼、急弯等")
                .font(.caption).foregroundColor(ContentView.sub)
            if navi.cruising { Text(navi.info).font(.footnote).foregroundColor(ContentView.sub) }
            GlassButton(title: navi.cruising ? "结束巡航" : "开始巡航",
                        icon: navi.cruising ? "stop.fill" : "sailcircle",
                        style: navi.cruising ? .clear : .tinted,
                        tint: ContentView.cyan,
                        enabled: !navi.navigating && !WebMotorSession.shared.running) {
                cruiseNote = ""
                if navi.cruising { navi.stopCruise() }
                else if !needAmapKey(), let err = navi.startCruise() { cruiseNote = err }
            }
            if !cruiseNote.isEmpty { Text(cruiseNote).font(.caption).foregroundColor(Color.orange) }
        }
    }

    // 二期C 组件槽一行：显隐开关 + 颜色预设（自动/白/金/青/绿/橙/红/粉/灰）
    private func slotRow(_ name: String, on: Binding<Bool>, color: Binding<Int>) -> some View {
        HStack {
            Toggle(name, isOn: on).foregroundColor(AppTheme.text).tint(ContentView.cyan)
            Menu {
                ForEach(Settings.slotColorNames.indices, id: \.self) { i in
                    Button(Settings.slotColorNames[i]) { color.wrappedValue = i }
                }
            } label: {
                HStack(spacing: 5) {
                    Circle().fill(Self.slotSwatch(Settings.slotColorValues[min(color.wrappedValue, Settings.slotColorValues.count - 1)]))
                        .frame(width: 13, height: 13)
                        .overlay(Circle().stroke(AppTheme.stroke, lineWidth: 0.8))
                    Text(Settings.slotColorNames[min(color.wrappedValue, Settings.slotColorNames.count - 1)])
                        .font(.caption)
                }
            }
            .frame(width: 92)
        }
    }

    /// 色板圆点颜色（"自动"用中灰示意）
    private static func slotSwatch(_ rgb565: UInt32) -> Color {
        if rgb565 == 0 { return Color(white: 0.55) }
        let r = Double((rgb565 >> 11) & 0x1F) / 31.0
        let g = Double((rgb565 >> 5) & 0x3F) / 63.0
        let b = Double(rgb565 & 0x1F) / 31.0
        return Color(red: r, green: g, blue: b)
    }

    // musicA.17 功能槽一行：功能四选一（速度/G值/胎压/天气）+ 颜色预设
    private func slotFuncRow(_ name: String, func selection: Binding<Int>, color: Binding<Int>) -> some View {        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name).foregroundColor(AppTheme.text)
                Spacer()
                Menu {
                    ForEach(Settings.slotColorNames.indices, id: \.self) { i in
                        Button(Settings.slotColorNames[i]) { color.wrappedValue = i }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(Self.slotSwatch(Settings.slotColorValues[min(color.wrappedValue, Settings.slotColorValues.count - 1)]))
                            .frame(width: 13, height: 13)
                            .overlay(Circle().stroke(AppTheme.stroke, lineWidth: 0.8))
                        Text(Settings.slotColorNames[min(color.wrappedValue, Settings.slotColorNames.count - 1)])
                            .font(.caption)
                    }
                }
                .frame(width: 92)
            }
            Picker(name, selection: selection) {
                ForEach(Settings.slotFuncNames.indices, id: \.self) { i in Text(Settings.slotFuncNames[i]).tag(i) }
            }
            .pickerStyle(.segmented)
        }
    }

    /// musicA.40/41：全屏指针 → 四功能槽全灰显；中央=时间 → 上/左上/右上灰显，下方可用
    private var fullscreenSlotsLocked: Bool { settings.centerFunc == 2 }
    private var centerTimeTopSidesLocked: Bool { settings.centerFunc == 1 }
    private var topSidesLocked: Bool { fullscreenSlotsLocked || centerTimeTopSidesLocked }

    // MARK: 圆屏设置（musicA.41 四分页壳）
    private var settingsCard: some View {
        CardView {
            Text("圆屏设置").foregroundColor(AppTheme.text).bold()
            Picker("圆屏设置分页", selection: $roundSettingsTab) {
                Text("表盘").tag(0)
                Text("壁纸·开机").tag(1)
                Text("音乐").tag(2)
                Text("方向").tag(3)
            }
            .pickerStyle(.segmented)
            .padding(.top, 4)

            if roundSettingsTab == 0 {
                WatchfaceStudioView(onJumpWallpaper: { roundSettingsTab = 1 })
            } else if roundSettingsTab == 1 {
                roundSettingsWallpaperTab(onSwitchToStageFace: {
                    WatchfaceStore.shared.activeFace = 0
                    roundSettingsTab = 0
                })
            } else if roundSettingsTab == 2 {
                roundSettingsMusicTab
            } else {
                roundSettingsOrientBrightTab
            }
        }
    }

    /// Tab1：开机动画、待机壁纸、动态背景（方案 A：联动表盘 ① 动效与壁纸）
    @ViewBuilder private func roundSettingsWallpaperTab(onSwitchToStageFace: @escaping () -> Void) -> some View {
        if WatchfaceStore.shared.activeFace != 0 {
            Button(action: onSwitchToStageFace) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .foregroundColor(AppTheme.accent)
                    Text("壁纸与动态背景在「① 动效与壁纸」表盘生效 · 点此切换预览")
                        .font(.caption.weight(.medium))
                        .foregroundColor(AppTheme.text)
                        .multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(AppTheme.accent)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppTheme.accentSoft))
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        Text("开机动画").foregroundColor(AppTheme.text).padding(.top, 2)
        Picker("开机动画", selection: $settings.bootBrand) {
            ForEach(Settings.bootBrands.indices, id: \.self) { i in Text(Settings.bootBrands[i]).tag(i) }
        }.tint(ContentView.cyan)
        Text(settings.bootStatus).font(.caption).foregroundColor(ContentView.sub)
        DeviceBackgroundCard(embedded: true)
    }

    /// Tab2：六槽表盘（连接态/电池两行 + 槽位 + 中央）
    @ViewBuilder private var roundSettingsSixSlotTab: some View {
        Text("六槽表盘").foregroundColor(AppTheme.text).padding(.top, 2)
        // musicA.41：连接态 / 电池各占一行，避免截断
        slotRow("连接态", on: $settings.slotConnOn, color: $settings.connColorIdx)
        slotRow("电量", on: $settings.slotBattOn, color: $settings.battColorIdx)
        Group {
            slotFuncRow("左上槽", func: $settings.slotFuncTL, color: $settings.slotTLColorIdx)
            slotFuncRow("右上槽", func: $settings.slotFuncTR, color: $settings.slotTRColorIdx)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("上方槽").foregroundColor(AppTheme.text)
                    Spacer()
                    Menu {
                        ForEach(Settings.slotColorNames.indices, id: \.self) { i in
                            Button(Settings.slotColorNames[i]) { settings.timeColorIdx = i }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Circle().fill(Self.slotSwatch(Settings.slotColorValues[min(settings.timeColorIdx, Settings.slotColorValues.count - 1)]))
                                .frame(width: 13, height: 13)
                                .overlay(Circle().stroke(AppTheme.stroke, lineWidth: 0.8))
                            Text(Settings.slotColorNames[min(settings.timeColorIdx, Settings.slotColorNames.count - 1)])
                                .font(.caption)
                        }
                    }
                    .frame(width: 92)
                }
                Picker("上方槽", selection: $settings.topFunc) {
                    ForEach(Settings.topFuncNames.indices, id: \.self) { i in
                        Text(Settings.topFuncNames[i]).tag(Settings.topFuncValues[i])
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        .disabled(topSidesLocked)
        .opacity(topSidesLocked ? 0.45 : 1)
        Group {
            slotFuncRow("下方槽", func: $settings.slotFuncBT, color: $settings.slotBTColorIdx)
        }
        .disabled(fullscreenSlotsLocked)
        .opacity(fullscreenSlotsLocked ? 0.45 : 1)
        Group {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("中央槽").foregroundColor(AppTheme.text)
                    Spacer()
                    Menu {
                        ForEach(Settings.slotColorNames.indices, id: \.self) { i in
                            Button(Settings.slotColorNames[i]) { settings.vehColorIdx = i }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Circle().fill(Self.slotSwatch(Settings.slotColorValues[min(settings.vehColorIdx, Settings.slotColorValues.count - 1)]))
                                .frame(width: 13, height: 13)
                                .overlay(Circle().stroke(AppTheme.stroke, lineWidth: 0.8))
                            Text(Settings.slotColorNames[min(settings.vehColorIdx, Settings.slotColorNames.count - 1)])
                                .font(.caption)
                        }
                    }
                    .frame(width: 92)
                }
                Picker("中央槽", selection: $settings.centerFunc) {
                    ForEach(Settings.centerFuncNames.indices, id: \.self) { i in
                        Text(Settings.centerFuncNames[i]).tag(i)
                    }
                }
                .pickerStyle(.segmented)
                // musicA.42：中央下挂样式紧贴中央槽，避免四分页长列表把下拉挤丢
                if settings.centerFunc == 1 {
                    Text("时间样式").foregroundColor(AppTheme.text).padding(.top, 4)
                    Picker("时间样式", selection: $settings.clockStyle) {
                        ForEach(0..<6, id: \.self) { i in Text(Settings.clockStyleNames[i]).tag(i) }
                    }
                    .tint(ContentView.cyan)
                    Text("中央=时间：圆屏隐上方/左上/右上，下方保留；时间块上移真圆心并放大，避免圆边裁切；内嵌小指针盘不印数字时间/日期。")
                        .font(.caption2).foregroundColor(ContentView.sub)
                }
                if settings.centerFunc == 0 {
                    Text("动画样式").foregroundColor(AppTheme.text).padding(.top, 4)
                    Picker("动画样式", selection: $settings.vehId) {
                        ForEach(Settings.vehBrandChoices, id: \.id) { item in
                            Text(item.title).tag(item.id)
                        }
                    }.tint(ContentView.cyan)
                    Text(settings.vehStatus).font(.caption).foregroundColor(ContentView.sub)
                    if settings.vehId == 4 {
                        DeviceCenterSpriteCard(embedded: true)
                            .padding(.top, 6)
                    }
                }
                if settings.centerFunc == 2 {
                    Text("表盘样式").foregroundColor(AppTheme.text).padding(.top, 4)
                    Picker("表盘样式", selection: $settings.clockStyle) {
                        ForEach(6..<9, id: \.self) { i in Text(Settings.clockStyleNames[i]).tag(i) }
                    }
                    .tint(ContentView.cyan)
                    .disabled(settings.fullFaceAB == 2)
                    Text("指针样式").foregroundColor(AppTheme.text).padding(.top, 4)
                    Picker("指针样式", selection: $settings.fullFaceAB) {
                        ForEach(Settings.fullFaceModes.indices, id: \.self) { i in Text(Settings.fullFaceModes[i]).tag(i) }
                    }
                    .tint(ContentView.cyan)
                    if settings.fullFaceAB == 2 {
                        HStack(alignment: .center, spacing: 12) {
                            Image("InfographDialPreview")
                                .resizable()
                                .scaledToFit()
                                .frame(width: 96, height: 96)
                                .clipShape(Circle())
                                .overlay(Circle().stroke(ContentView.sub.opacity(0.35), lineWidth: 1))
                            VStack(alignment: .leading, spacing: 6) {
                                Text("C Infograph 预览（arcs-v6）")
                                    .font(.caption).foregroundColor(AppTheme.text)
                                Text("选中即载入 arcs-v6 烘焙底图并下发；弧文字切线平行（天气/AQI 字脚朝圆心，BAT/UVI 字脚朝外）；色轨与读数由固件叠画。升级后须点「重新下发底图」。")
                                    .font(.caption2).foregroundColor(ContentView.sub)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button {
                                    BackgroundBridge.shared.applyInfographBase(push: true)
                                } label: {
                                    Text("重新下发底图")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ContentView.cyan))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 6)
                    }
                    Text(settings.fullFaceAB == 2
                         ? "C Infograph：四黑心子盘 SPD/LIVE G/TPMS/WX + 外四弧（天气/电量/AQI/UVI）。表盘样式（石英/运动/罗马）在本款停用。四槽灰显。"
                         : "表盘样式：石英三针（细刻度+红秒针）/ 运动三针（粗胶囊+蓝秒针）/ 罗马时标。指针样式：A 纯净；B 外环四功能圈；C Infograph 四弧。四槽设置灰显。")
                        .font(.caption2).foregroundColor(ContentView.sub)
                }
            }
            .onChange(of: settings.centerFunc) { newVal in
                // fix4：切入全屏指针时把样式钳到 6..8，切回中央时间时钳到 0..5。
                if newVal == 2 && (settings.clockStyle < 6 || settings.clockStyle > 8) {
                    settings.clockStyle = 6
                } else if newVal == 1 && settings.clockStyle > 5 {
                    settings.clockStyle = 0
                }
            }
            Text("上方槽选「时间」显示顶栏小日期与大时钟及每秒红点；「隐藏」则清空上方。中央=时间隐上/左上/右上。全屏指针隐四功能槽。")
                .font(.caption2).foregroundColor(ContentView.sub)
            Text(settings.faceCfgStatus).font(.caption).foregroundColor(ContentView.sub)
            Text(settings.slotModesStatus).font(.caption).foregroundColor(ContentView.sub)
        }
    }

    /// Tab3：音乐控制
    @ViewBuilder private var roundSettingsMusicTab: some View {
        Text("音乐控制").foregroundColor(AppTheme.text).padding(.top, 2)
        Toggle("蓝牙媒体按键（QQ 音乐等）", isOn: $settings.musicHID).foregroundColor(AppTheme.text).tint(ContentView.pink)
        Text("播放风格").foregroundColor(AppTheme.text)
        Picker("播放风格", selection: $settings.musicStyle) {
            ForEach(Settings.musicStyleNames.indices, id: \.self) { i in Text(Settings.musicStyleNames[i]).tag(i) }
        }.tint(ContentView.cyan)
        Text("精选 4 套旗舰风格，支持 240×240 高清封面与 30+fps 局部刷屏丝滑旋转；轻点底部或歌名区一键切入 3 行滚动歌词。")
            .font(.caption2).foregroundColor(ContentView.sub)
        Text(settings.musicStyleStatus).font(.caption).foregroundColor(ContentView.sub)
        Text("封面背景").foregroundColor(AppTheme.text)
        Picker("封面背景", selection: $settings.musicBgMode) {
            ForEach(Settings.musicBgNames.indices, id: \.self) { i in Text(Settings.musicBgNames[i]).tag(i) }
        }.tint(ContentView.cyan)
        Text("由圆屏按当前封面实时生成，不额外占蓝牙带宽；全部 4 套播放风格及歌词页均完整生效。")
            .font(.caption2).foregroundColor(ContentView.sub)
        Text(settings.musicBgStatus).font(.caption).foregroundColor(ContentView.sub)
        Toggle("音乐封面旋转（圆屏）", isOn: $settings.coverSpin).foregroundColor(AppTheme.text).tint(ContentView.pink)
        Text("圆屏播放音乐时封面支持 30+fps 局部刷屏丝滑旋转；关闭后封面静止。设置立即下发。")
            .font(.caption2).foregroundColor(ContentView.sub)
        Text(settings.coverSpinStatus).font(.caption).foregroundColor(ContentView.sub)
        if settings.musicHID {
            Text(ble.mediaHIDSupported
                 ? (ble.mediaHIDReady && ble.mediaHIDMode ? "媒体按键已就绪" : ble.mediaAMSControls > 0 && ble.mediaHIDMode ? "AMS 媒体控制已就绪，HID 当前不可用" : "请在 iPhone 设置 → 蓝牙中配对 MotoNav；按圆屏配对码提示完成")
                 : "需要圆屏 HID 固件 v7.9.0 或更新版，连接后自动同步")
                .font(.caption).foregroundColor(ContentView.sub)
            if !ble.mediaSongInfo.isEmpty {
                Text(ble.mediaSongInfo).font(.caption).foregroundColor(ContentView.cyan)
            }
            Toggle("显示逐句歌词", isOn: $settings.musicLyrics).foregroundColor(AppTheme.text).tint(ContentView.pink)
            Text("开启后自动从 LRCLIB 匹配时间轴歌词，推送当前句 + 下两句共 3 行；全风格轻点歌名/底部区展开沉浸歌词页。")
                .font(.caption).foregroundColor(ContentView.sub)
            if !settings.musicLyrics && ble.mediaLyricsActive { Text("正在关闭圆屏歌词…").font(.caption).foregroundColor(ContentView.sub) }
            if settings.musicLyrics {
                Text(ble.mediaLyricsSupported ? ble.mediaLyricsStatus : "需要圆屏固件 v7.11.0 或更新版")
                    .font(.caption).foregroundColor(ContentView.cyan)
            }
            Text("先在 Apple Music / 网易云 / QQ 音乐开始播放，再用圆屏控制。新固件通过 iPhone AMS 显示歌名、歌手和状态。HID SENT 表示按键已发送。")
                .font(.caption).foregroundColor(ContentView.sub)
            if appleMusicAuthGranted {
                Text("✓ 已授权 Apple Music 原图直读：播放 Apple Music 时圆屏封面 100% 与手机一致")
                    .font(.caption).foregroundColor(AppTheme.green)
            } else {
                GlassChip(title: "授权 Apple Music 原图封面", icon: "photo.on.rectangle.angled", tint: ContentView.cyan) {
                    MusicBridge.shared.authorize {
                        appleMusicAuthGranted = MusicBridge.shared.appleMusicAuthorized
                    }
                }
                Text("主用 Apple Music 时建议点此授权，圆屏将直接读取手机锁屏同款高清原图，不再走联网反查。")
                    .font(.caption2).foregroundColor(ContentView.sub)
            }
            Color.clear.frame(height: 0).onAppear {
                appleMusicAuthGranted = MusicBridge.shared.appleMusicAuthorized
            }
        } else {
            GlassChip(title: "授权 Apple Music 圆屏控制", icon: "music.note", tint: ContentView.cyan) { MusicBridge.shared.authorize() }
        }
        Text("关闭蓝牙媒体按键后，改用系统音乐 App 控制。不读取来电号码。巡航连续停车 10 分钟自动结束。")
            .font(.caption).foregroundColor(ContentView.sub)
    }

    /// Tab4：圆屏方向 → 亮度
    @ViewBuilder private var roundSettingsOrientBrightTab: some View {
        Text("圆屏方向").foregroundColor(AppTheme.text).padding(.top, 2)
        RotationDial(degrees: $settings.rotationDeg)
            .disabled(settings.autoRotate)
            .opacity(settings.autoRotate ? 0.45 : 1)
        Text(settings.autoRotate
             ? "自适应旋转开启时手动圆盘停用；关掉后可再手动调角度。"
             : "按住圆盘转动（顺时针为正），粉色指针是画面上方在圆屏上朝的方向，圆屏会跟着实时转。转到 0°/90°/180°/270° 附近会吸住。任意角度要圆屏固件 v7.10.1；旧固件会转到最接近的 90°")
            .font(.caption2).foregroundColor(ContentView.sub)
        Toggle("自适应旋转", isOn: $settings.autoRotate)
            .foregroundColor(AppTheme.text).tint(ContentView.pink)
        Text("圆屏用板载 QMI8658 重力吸附到 0°/90°/180°/270° 保持朝正（非罗盘；近水平放置时冻结）。需固件 musicA.111+。")
            .font(.caption2).foregroundColor(ContentView.sub)
        Text("刷新速度").foregroundColor(AppTheme.text).padding(.top, 6)
        Picker("刷新速度", selection: Binding(get: { ble.screenMHz }, set: { ble.setScreenMHz($0) })) {
            Text("40 标准").tag(40); Text("60").tag(60); Text("80").tag(80)
        }
        .pickerStyle(.segmented)
        .disabled(!ble.isReady)
        Toggle("快速刷屏", isOn: Binding(get: { ble.screenFast == 1 }, set: { ble.setScreenFast($0) }))
            .foregroundColor(AppTheme.text).tint(ContentView.pink)
            .disabled(!ble.isReady)
        Text(ble.screenMHz < 0
             ? "越快画面撕裂越轻；花屏就切回 40、关掉快速刷屏。切换后圆屏会自动重启。现在的值要等圆屏显示过小地图才知道"
             : "越快画面撕裂越轻；花屏就切回 40、关掉快速刷屏。切换后圆屏会自动重启")
            .font(.caption2).foregroundColor(ContentView.sub)
        Toggle("亮度跟着昼夜自动调", isOn: $settings.brightAuto).foregroundColor(AppTheme.text).tint(ContentView.pink)
        if settings.brightAuto {
            HStack {
                Text("白天").foregroundColor(AppTheme.text)
                Slider(value: $settings.brightDay, in: 5...255, step: 5).tint(ContentView.pink)
                Text("\(Int(settings.brightDay))").font(.caption).foregroundColor(ContentView.sub).frame(width: 34)
            }
            HStack {
                Text("夜间").foregroundColor(AppTheme.text)
                Slider(value: $settings.brightNight, in: 5...255, step: 5).tint(ContentView.pink)
                Text("\(Int(settings.brightNight))").font(.caption).foregroundColor(ContentView.sub).frame(width: 34)
            }
            if !settings.brightDesc.isEmpty { Text(settings.brightDesc).font(.caption2).foregroundColor(ContentView.sub) }
        } else {
            HStack {
                Text("亮度").foregroundColor(AppTheme.text)
                Slider(value: $settings.brightness, in: 5...255, step: 5).tint(ContentView.pink)
                Text("\(Int(settings.brightness))").font(.caption).foregroundColor(ContentView.sub).frame(width: 34)
            }
        }
    }

    private var displayCard: some View {
        CardView {
            Text("圆屏显示").foregroundColor(AppTheme.text).bold()
            Toggle("路程进度环", isOn: $settings.progressRing).foregroundColor(AppTheme.text).tint(Self.pink)
            Toggle("屏幕保护", isOn: $settings.saverOn).foregroundColor(AppTheme.text).tint(Self.pink)
            HStack {
                Text("屏保样式").foregroundColor(AppTheme.text)
                Spacer()
                Picker("屏保样式", selection: $settings.saverStyle) {
                    Text("机器人表情").tag(0); Text("赛博鱼缸").tag(1)
                }.tint(ContentView.cyan)
            }
            Toggle("路口放大图", isOn: $settings.crossOn).foregroundColor(AppTheme.text).tint(Self.pink)
            Text("导航到路口前，高德路口放大图会经真 16 色自适应量化与夜间路面对比增强后叠在小地图上方（远距 256×141 / 临近 304×168），保留真实路牌与箭头色相；先发预览秒出图、再补清晰全图。配套圆屏固件 musicA.232 或更新版效果最佳")
                .font(.caption).foregroundColor(Self.sub)
            Text("待机页静置 60 秒后进入：黑底白色眼睛动画（呼吸、眨眼、扫视），倾斜设备时眼神跟着重力走，轻敲/猛晃会惊一下，久置会犯困、半睡、打盹，触摸即醒。样式可选「机器人表情」或「赛博鱼缸」（ASCII 鱼群实时游动：8 条鱼 + 章鱼、气泡、水草）。样式切换需圆屏固件 musicA.182 或更新版")
                .font(.caption).foregroundColor(Self.sub)
            Picker("预判", selection: $settings.leadMs) {
                Text("关闭").tag(0); Text("0.3秒").tag(300); Text("0.6秒").tag(600)
            }.pickerStyle(.segmented)
            Text("地图状态：\(map.shortStatus)").font(.caption).foregroundColor(Self.sub)
            HStack {
                Text("风格").foregroundColor(AppTheme.text)
                Spacer()
                Picker("风格", selection: $settings.theme) {
                    ForEach(settings.overseasNav ? Settings.overseasThemeOrder : Settings.themeOrder, id: \.self) { t in Text(Settings.themeName(t)).tag(t) }
                }
                .tint(ContentView.cyan)
            }
            Text(Settings.themeDesc(settings.theme)).font(.caption2).foregroundColor(ContentView.sub)
            if settings.theme == 20 {
                Picker("极简线稿档位", selection: $settings.beelineEnhanced) {
                    Text("模式 A · 纯净极简").tag(false)
                    Text("模式 B · 路名读秒轻增强").tag(true)
                }
                .pickerStyle(.segmented)
                Text("模式 A 仅留黑底白线 + 巨幅转向与外圈进度弧；模式 B 叠入极淡路名、车道、右侧读秒微胶囊与车速。导航中双击圆屏中央亦可即时切换（双向同步）。")
                    .font(.caption2).foregroundColor(ContentView.sub)
            }
            GlassChip(title: "重置连接动画「首次」标记", foreground: ContentView.sub, compact: true) {
                connectAnim.resetFirstFlag()
            }
            Text("启动自动连接、圆屏页「连接」都会弹出 AirPods 式 3D 动画。重置后下一次视为首次配对。")
                .font(.caption2).foregroundColor(ContentView.sub)
            // 国外导航（0.16.2.182）：手动切换国内/国外；国外 Apple/Google 成对切换，国内链路完全不动。
            Text("导航区域").foregroundColor(AppTheme.text)
            Picker("导航区域", selection: Binding(
                get: { settings.overseasNav },
                set: { settings.overseasNav = $0 }
            )) {
                Text("国内").tag(false)
                Text("国外").tag(true)
            }
            .pickerStyle(.segmented)
            Text(settings.overseasNav
                 ? "国外：Apple 免 Key；Google 需在 Key 设置填 Google Maps API Key。规划路线时前台预取沿线底图，切后台靠缓存继续供图。"
                 : "国内：高德 SDK 导航 + 高德/天地图底图，保持原有行为。")
                .font(.caption2).foregroundColor(ContentView.sub)
            if settings.overseasNav {
                Text("国外数据源").foregroundColor(AppTheme.text)
                Picker("国外数据源", selection: Binding(
                    get: { settings.overseasProvider },
                    set: { settings.setOverseasProvider($0) }
                )) {
                    Text("Apple").tag(OverseasProvider.apple)
                    Text("Google").tag(OverseasProvider.google)
                }
                .pickerStyle(.segmented)
                if settings.overseasProvider == .google && settings.googleKeyInUse.isEmpty {
                    Text("未填 Google Key：请在下方 Key 设置粘贴（Routes API + Static Maps 底图都要用）。")
                        .font(.caption2).foregroundColor(.orange)
                }
                Text("海外已开放全套圆屏样式（除高德专属「晨昏双景」）；选择样式 15/16/17/19 时，Apple 与 Google 源均自动开启 3D 视角与 3D 建筑物。")
                    .font(.caption2).foregroundColor(ContentView.sub)
            }
            Toggle("小地图", isOn: $settings.mapOn).foregroundColor(AppTheme.text).tint(ContentView.pink)
            if settings.mapOn {
                if !settings.overseasNav {
                    Text("地图来源").foregroundColor(AppTheme.text)
                    Picker("地图来源", selection: Binding(
                        get: { settings.mapSource },
                        set: { settings.setMapSource($0) }
                    )) {
                        Text("高德").tag(MapFeeder.SRC_AMAP)
                        Text("天地图").tag(MapFeeder.SRC_TDT)
                    }
                    .pickerStyle(.segmented)
                    Text(settings.mapSource == MapFeeder.SRC_TDT
                         ? "天地图 vec_w HTTP 底图 → RLE/BLE；罪恶都市可叠高德建筑轮廓（仅前台提取）。锁屏只发已缓存包。"
                         : "高德 SDK 截图底图；「卫星图」风格仍走天地图 img_w。底图全程走 BLE 分包。")
                        .font(.caption2).foregroundColor(ContentView.sub)
                    if settings.mapSource == MapFeeder.SRC_TDT && settings.tdtKeyInUse.isEmpty {
                        Text("未填天地图 Key：取图会明确失败。打开下方「Key 设置」粘贴服务端 Key。")
                            .font(.caption2).foregroundColor(.orange)
                    }
                }
                if (settings.overseasNav && (settings.theme == 1 || settings.theme == 14))
                    || (!settings.overseasNav && (settings.theme == 1 || settings.theme == 14 || settings.theme == 15 || settings.theme == 16 || settings.theme == 17 || settings.theme == 19) && (settings.mapSource == MapFeeder.SRC_AMAP || settings.mapSource == MapFeeder.SRC_TDT)) {
                    Toggle("俯视建筑轮廓", isOn: $settings.buildings).foregroundColor(AppTheme.text).tint(ContentView.pink)
                    Text(ble.buildingsSupported
                         ? (settings.overseasNav
                            ? "圆屏支持建筑图层：样式 15/16/17/19 自动开启 3D 建筑，样式 1/14 由此开关控制"
                            : (settings.theme == 19
                               ? "样式 19「立体城市3D」自动提取两档 3D 建筑与主干道柔边；导航页在圆屏中部单指上下滑可实时缩放（250m–1100m），双击回自动车速缩放"
                               : (settings.mapSource == MapFeeder.SRC_TDT
                                  ? "圆屏支持建筑图层：底图天地图，轮廓来自高德双截图（须前台预缓存）"
                                  : "圆屏支持建筑图层，样式 16/17 前台真 3D 语义楼宇 + 锁屏自动切预缓存 3D 建筑")))
                         : "正在查询圆屏建筑能力；确认前先显示普通底图")
                        .font(.caption2).foregroundColor(ContentView.sub)
                    if ble.isReady && !ble.buildingsSupported {
                        GlassChip(title: "重新查询建筑能力", foreground: ContentView.cyan, compact: true) { ble.retryBuildingCapability() }
                    }
                }
                if !map.buildingInfo.isEmpty { Text(map.buildingInfo).font(.caption).foregroundColor(ContentView.sub) }
                if !map.status.isEmpty { Text(map.status).font(.caption).foregroundColor(ContentView.sub) }   // 0.16.2.224：显示 M04 帧源/楼数，可确认 Apple 托底是否在工作
                if !settings.overseasNav || settings.theme == 18 {
                    Text(map.mfcStatus).font(.caption).foregroundColor(ContentView.sub)   // 0.16.2.229：M04 独立状态行（源/Key/楼数/原因码/门闸/冷却），不被 2D 块状态覆盖
                }
                Text(map.offlineStatus).font(.caption).foregroundColor(ContentView.sub)
                HStack(spacing: 8) {
                    Text(cacheSizeText.isEmpty ? "地图缓存：计算中…" : cacheSizeText)
                        .font(.caption2).foregroundColor(ContentView.sub)
                    Spacer()
                    GlassChip(title: "清理缓存", foreground: ContentView.pink, compact: true) {
                        showClearCacheConfirm = true
                    }
                }
                .onAppear { refreshMapCacheSize() }
                .onChange(of: map.offlineStatus) { _ in refreshMapCacheSize() }
                .alert("清理地图缓存", isPresented: $showClearCacheConfirm) {
                    Button("取消", role: .cancel) {}
                    Button("立即清理", role: .destructive) {
                        let freed = map.clearAllMapCaches()
                        let mb = Double(freed) / 1_048_576.0
                        cacheSizeText = String(format: "已释放 %.1f MB · 当前 0 MB / 512 MB（满载自动清理旧块）", mb)
                    }
                } message: {
                    Text("将清除本地沿线离线底图与海外 3D 建筑缓存（收藏路线与偏好设置不受影响），下次导航自动按需重新缓存。")
                }
                Text(settings.overseasNav
                     ? "Google 源底图与 3D 建筑支持锁屏后台实时获取；Apple 源请在前台等沿线缓存完成后再锁屏。"
                     : "选定路线后请在前台等沿线底图/建筑缓存完成；锁屏后只发送已缓存包，不再新开高德双截图。")
                    .font(.caption2).foregroundColor(ContentView.sub)
                Text("走过的路线").foregroundColor(AppTheme.text)
                Picker("走过的路线", selection: $settings.trail) {
                    Text("变灰").tag(1); Text("擦除").tag(2)
                }
                .pickerStyle(.segmented)
                Toggle("清爽模式", isOn: $settings.clean).foregroundColor(AppTheme.text).tint(ContentView.pink)
                Text("清爽模式：地图保留，去掉红绿灯、电子眼、安全提示、测速牌和行程信息").font(.caption2).foregroundColor(ContentView.sub)
                Toggle("等红灯自动缩放", isOn: $settings.redlightZoom).foregroundColor(AppTheme.text).tint(ContentView.pink)
                Text("等红灯自动缩放：导航/巡航停车约 3 秒后微远推呼吸（3–20 秒）并隐藏主题网格；起步恢复车速缩放。默认关。")
                    .font(.caption2).foregroundColor(ContentView.sub)
            }
            Text("夜间配色").foregroundColor(AppTheme.text)
            Picker("夜间配色", selection: $settings.nightMode) {
                Text("自动（日出日落）").tag(0); Text("白天").tag(1); Text("夜间").tag(2)
            }
            .pickerStyle(.segmented)
            if !settings.nightDesc.isEmpty { Text(settings.nightDesc).font(.caption2).foregroundColor(ContentView.sub) }
            Toggle("弯道急缓上色", isOn: $settings.curve).foregroundColor(AppTheme.text).tint(ContentView.pink)
            Divider()
            Text("氛围（节日 / 天气）").foregroundColor(AppTheme.text)
            Text("节日氛围").foregroundColor(AppTheme.text)
            Picker("节日氛围", selection: $settings.atmoFestMode) {
                Text("自动").tag(0); Text("手动").tag(1); Text("关").tag(2)
            }
            .pickerStyle(.segmented)
            if settings.atmoFestMode == 1 {
                HStack {
                    Text("手动节日").foregroundColor(AppTheme.text)
                    Spacer()
                    Picker("手动节日", selection: $settings.atmoFestManual) {
                        ForEach(0..<Settings.atmoFestNames.count, id: \.self) { i in
                            Text(Settings.atmoFestNames[i]).tag(i)
                        }
                    }
                }
            }
            Text("天气氛围").foregroundColor(AppTheme.text)
            Picker("天气氛围", selection: $settings.atmoWxMode) {
                Text("自动").tag(0); Text("手动").tag(1); Text("关").tag(2)
            }
            .pickerStyle(.segmented)
            if settings.atmoWxMode == 1 {
                HStack {
                    Text("手动天气").foregroundColor(AppTheme.text)
                    Spacer()
                    Picker("手动天气", selection: $settings.atmoWxManual) {
                        Text("无").tag(0); Text("雨").tag(1); Text("雪").tag(2); Text("雾").tag(3); Text("晴夜星尘").tag(4)
                    }
                }
            }
            Text("氛围强度").foregroundColor(AppTheme.text)
            Picker("氛围强度", selection: $settings.atmoStrength) {
                Text("轻").tag(0); Text("标准").tag(1); Text("浓").tag(2)
            }
            .pickerStyle(.segmented)
            Toggle("锁定皮肤（节日/天气不打扰）", isOn: $settings.atmoLock).foregroundColor(AppTheme.text).tint(ContentView.pink)
            if !settings.atmoDesc.isEmpty { Text(settings.atmoDesc).font(.caption2).foregroundColor(ContentView.sub) }
            Text("氛围只叠加粒子与挂件，不换地图主题；高速自动减密度，HUD 永远在氛围之上。").font(.caption2).foregroundColor(ContentView.sub)
        }
    }
    private var favoritesCard: some View {
        let regionPlaces = favorites.places.filter { $0.isOverseas == settings.overseasNav }
        return CardView {
            HStack(spacing: 6) {
                Image(systemName: "star.fill")
                    .font(.subheadline)
                    .foregroundColor(Color(red: 1.0, green: 0.78, blue: 0.16))
                Text(settings.overseasNav ? "海外常用目的地" : "常用目的地")
                    .foregroundColor(AppTheme.text).bold()
                Spacer()
                if !regionPlaces.isEmpty {
                    Text("\(regionPlaces.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(Self.sub)
                }
            }
            if regionPlaces.isEmpty {
                Text("选择目的地后点终点右侧 ★ 收藏")
                    .font(.footnote).foregroundColor(Self.sub)
            }
            ForEach(regionPlaces) { place in
                HStack(spacing: 10) {
                    Button {
                        page = 0
                        if settings.overseasNav {
                            ovPickPlace(place.searchPlace)
                        } else {
                            choose(place.searchPlace)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "mappin.and.ellipse")
                                .font(.caption)
                                .foregroundColor(AppTheme.accent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(place.name)
                                    .font(.body.weight(.medium))
                                    .foregroundColor(AppTheme.text)
                                    .lineLimit(1)
                                if !place.address.isEmpty {
                                    Text(place.address)
                                        .font(.caption2)
                                        .foregroundColor(Self.sub)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    GlassChip(title: "移除", foreground: ContentView.sub, compact: true) { favorites.remove(place) }
                }
                if place.id != regionPlaces.last?.id {
                    Divider().background(ContentView.stroke.opacity(0.45))
                }
            }
        }
    }

    private var voiceCard: some View {
        CardView {
            Text("语音").foregroundColor(AppTheme.text).bold()
            Toggle("导航静音", isOn: $settings.voiceMuted)
            Toggle("播报时压低音乐", isOn: $settings.duck)
            Picker("系统音色", selection: $voiceID) {
                Text("自动优选中文").tag("")
                // speechVoices() 很重，缓存中文列表，避免每次 body 评估都扫一遍
                ForEach(Self.zhSpeechVoices, id: \.identifier) { voice in
                    Text(voice.name).tag(voice.identifier)
                }
            }
            Text("语速"); Slider(value: $voiceRate, in: 0.3...0.6)
            Text("音调"); Slider(value: $voicePitch, in: 0.7...1.4)
            GlassChip(title: "试听播报", icon: "speaker.wave.2", tint: Self.pink) { Speech.shared.test() }
        }.foregroundColor(AppTheme.text).tint(Self.pink)
    }

    private static let zhSpeechVoices: [AVSpeechSynthesisVoice] = {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("zh") }
    }()

    // MARK: Key 设置
    private var keyCard: some View {
        CardView {
            Text("Key 设置").foregroundColor(AppTheme.text).bold()
            Text("高德 Key：\(Settings.mask(settings.amapKeyInUse))（搜索、导航、巡航用）")
                .font(.footnote).foregroundColor(settings.amapKeyInUse.isEmpty ? Color.orange : ContentView.sub)
            Text("天地图 Key：\(Settings.mask(settings.tdtKeyInUse))（地图来源「天地图」或「卫星图」用）")
                .font(.footnote).foregroundColor((settings.mapSource == MapFeeder.SRC_TDT || settings.theme == 10) && settings.tdtKeyInUse.isEmpty ? Color.orange : ContentView.sub)
            Text("和风天气：\(weather.host.isEmpty || weather.key.isEmpty ? "未配置（可选）" : "已配置")")
                .font(.footnote).foregroundColor(ContentView.sub)
            GlassChip(title: settings.keysMissing ? "去填写" : "修改", icon: "key", tint: ContentView.cyan) { showKeys = true }
        }
    }

    /// 没填高德 key：弹出填写页，返回 true（调用的地方就不往下做了）。
    /// 0.16.2.182：国外导航不依赖高德 key（搜索走 Apple/Google），不拦。
    private func needAmapKey() -> Bool {
        if settings.overseasNav { return false }
        if settings.amapKeyInUse.isEmpty { hideKeyboard(); showKeys = true; return true }
        return false
    }

    // MARK: 外部红绿灯读秒（0.16.2.209：局域网 UDP 19876 + 可选 HTTP JSON）
    private var extLightCard: some View {
        CardView {
            Text("信号灯读秒").foregroundColor(AppTheme.text).bold()
            Toggle("接收外部读秒（UDP 19876）", isOn: $settings.extLightEnabled)
                .foregroundColor(AppTheme.text).tint(Self.cyan)
            if settings.extLightEnabled {
                TextField("可选 HTTP JSON 地址（留空仅用 UDP 广播）", text: $settings.extLightUrl)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .keyboardType(.URL)
                    .font(.footnote)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(AppTheme.bg.opacity(0.6)))
                Text("状态：\(extLight.diagSummary)")
                    .font(.caption.monospaced())
                    .foregroundColor(ContentView.sub)
                Text("iPhone 开热点给安卓副机/车机时，向局域网 UDP 19876 发送高德 60073 JSON 即可零配置显示单/多向读秒。")
                    .font(.caption2)
                    .foregroundColor(ContentView.sub)
            }
        }
    }

    // MARK: 调试信息
    private var debugReportText: String {
        """
        版本：\(APP_VERSION)
        圆屏：\(ble.status)
        已发送 \(ble.sentCountUI) 条，最近：\(ble.lastSent)
        \(ble.screenStats)
        导航：\(navi.info)
        路名：\(navi.uiRoad)
        \(navi.laneRaw)
        电子眼：\(navi.camRaw)
        路口图：\(navi.crossDebug)
        GPS诊断：\(navi.gpsDebug)
        LiveActivity：\(NavLiveActivityBridge.diagText)
        Watch联动：\(WatchNavBridge.shared.diagSummary)
        灯态API：\(navi.apiProbe)
        外部读秒：\(extLight.diagSummary)
        巡航：\(navi.cruiseRaw)
        \(navi.extraInfo)
        小地图：\(map.infoText)
        地图数据累计发送 \(ble.bulkKB) KB
        天气：\(weather.info)
        """
    }

    private var debugCard: some View {
        CardView {
            HStack(spacing: 10) {
                GlassChip(title: showDebug ? "收起调试信息" : "调试信息", icon: "ladybug", tint: ContentView.cyan) { showDebug.toggle() }
                if showDebug {
                    GlassChip(
                        title: debugCopied ? "已复制 ✓" : "复制调试信息",
                        icon: debugCopied ? "checkmark" : "doc.on.doc",
                        tint: debugCopied ? Color.green : Self.pink
                    ) {
                        UIPasteboard.general.string = debugReportText
                        debugCopied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            debugCopied = false
                        }
                    }
                }
            }
            if showDebug {
                Text(debugReportText)
                .font(.caption.monospaced())
                .foregroundColor(ContentView.sub)
                .textSelection(.enabled)
            }
        }
    }

    // MARK: 外观（FO-204：自动 / 手动白 / 手动黑）
    private var appearanceCard: some View {
        CardView {
            Text("外观").foregroundColor(AppTheme.text).bold()
            Picker("外观", selection: $settings.appearance) {
                Text("自动").tag(0); Text("手动白").tag(1); Text("手动黑").tag(2)
            }
            .pickerStyle(.segmented)
            Text("自动：跟随系统白夜；手动白 / 手动黑：强制浅色或深色。圆屏小地图昼夜由「圆屏 → 夜间配色」控制。")
                .font(.caption2).foregroundColor(AppTheme.sub)
        }
    }

    // MARK: 折叠屏适配（iPhone Duo，iOS v0.15.0）
    private var duoCard: some View {
        CardView {
            Text("折叠屏适配").foregroundColor(AppTheme.text).bold()
            Picker("导航条摆位", selection: $settings.tabPlacement) {
                ForEach(TabPlacement.allCases, id: \.rawValue) { p in Text(p.name).tag(p.rawValue) }
            }
            .pickerStyle(.segmented)
            Text("iOS 26+ 用系统 TabView 液态玻璃底栏；Duo 外屏走系统侧栏（贴信号/电量同侧），不再自绘左轨。旧系统仍可在此手动固定底部 / 右侧。")
                .font(.caption2).foregroundColor(AppTheme.sub)
        }
    }

    // MARK: 底部导航条（对齐 Apple Music：悬浮液态玻璃胶囊，内容从后方穿过时实时透色）——0.15.10 样式回归
    private var bottomBar: some View {
        HStack(spacing: 0) {
            ForEach(0..<TabSpec.count, id: \.self) { i in tabButton(i) }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .tabBarLiquidGlass(Capsule())
        .padding(.horizontal, 18)
        .padding(.bottom, 10)
    }

    private func tabButton(_ i: Int) -> some View {
        let selected = page == i
        let accent = AppTheme.tabAccents[i]
        return Button {
            hideKeyboard()
            page = i
        } label: {
            VStack(spacing: 2) {
                ZStack {
                    // Apple Music：选中态是图标后的软色圆晕，不是整格白胶囊（白胶囊会盖死玻璃折射）
                    if selected {
                        Circle()
                            .fill(accent.opacity(0.18))
                            .frame(width: 44, height: 32)
                    }
                    Image(systemName: selected ? TabSpec.fillIcons[i] : TabSpec.icons[i])
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(selected ? accent : AppTheme.sub.opacity(0.72))
                        .frame(width: 44, height: 28)
                }
                Text(TabSpec.titles[i])
                    .font(.system(size: 10, weight: selected ? .semibold : .medium))
                    .foregroundColor(selected ? accent : AppTheme.sub.opacity(0.72))
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: 右侧竖栏（Duo 外屏：同系液态玻璃竖条）——0.15.10 样式回归
    private func rightRail(systemEdge: CGFloat) -> some View {
        VStack(spacing: 6) {
            Spacer(minLength: systemEdge > 0 ? 170 : 12)
            ForEach(0..<TabSpec.count, id: \.self) { i in railButton(i) }
            Spacer(minLength: 12)
        }
        .padding(.vertical, 10)
        .frame(width: max(66, systemEdge))
        .tabBarLiquidGlass(Capsule())
        .padding(.vertical, 8).padding(.trailing, 6)
    }

    private func railButton(_ i: Int) -> some View {
        let selected = page == i
        let accent = AppTheme.tabAccents[i]
        return Button {
            hideKeyboard()
            page = i
        } label: {
            VStack(spacing: 2) {
                ZStack {
                    if selected {
                        Circle()
                            .fill(accent.opacity(0.18))
                            .frame(width: 46, height: 34)
                    }
                    Image(systemName: selected ? TabSpec.fillIcons[i] : TabSpec.icons[i])
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(selected ? accent : AppTheme.sub.opacity(0.72))
                        .frame(width: 46, height: 30)
                }
                Text(TabSpec.titles[i])
                    .font(.system(size: 10, weight: selected ? .semibold : .medium))
                    .foregroundColor(selected ? accent : AppTheme.sub.opacity(0.72))
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(width: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func refreshMapCacheSize() {
        DispatchQueue.global(qos: .utility).async {
            let total = RouteMapCache.shared.totalBytes() + OverseasMvtBuildings.cacheBytes()
            let mb = Double(total) / 1_048_576.0
            let text = mb < 10.0 && total > 0
                ? String(format: "地图缓存：%.1f MB / 512 MB（满载自动清理旧块）", mb)
                : "地图缓存：\(Int(mb.rounded())) MB / 512 MB（满载自动清理旧块）"
            DispatchQueue.main.async { self.cacheSizeText = text }
        }
    }

    // MARK: - 0.16.2.253 NavKit 级全屏零 TabBar 地图首页 & 悬浮胶囊 & 选点 / 算路 / 搜索 / 中心抽屉

    private var hasActiveRoutePlan: Bool {
        settings.overseasNav ? (ovEnd != nil) : (dest != nil)
    }

    private func navKitHomeShell(wide: Bool) -> some View {
        let dark = settings.appearance == 2 || (settings.appearance == 0 && colorScheme == .dark)
        return ZStack {
            // 1. 满屏可交互地图底层（直顶灵动岛与底部安全区，支持单点选 POI 与多路线预览）
            NavKitHomeMapView(
                overseas: settings.overseasNav,
                night: dark || settings.paletteNight,
                cnRoutes: navi.routeOptions,
                cnSelectedId: navi.selectedRouteID,
                cnGhost: navi.shareRoute?.pts.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) } ?? [],
                cnDest: navi.destCoord,
                cnVias: navi.vias.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng) },
                ovRoutes: ovRoutes,
                ovSelectedIdx: ovSelected,
                droppedPoi: droppedPoi,
                recenterToken: recenterToken
            ) { lat, lng, isOverseas in
                handleHomeMapTap(lat: lat, lng: lng, isOverseas: isOverseas)
            }

            // 2. 顶部悬浮层（导航/骑行返回横幅 + 左上灵动蓝牙胶囊 + 右上合并[历史|圆屏设置]药丸 + 区域/定位按钮）
            VStack(spacing: 10) {
                ActiveNavigationBanner(showWebMotor: $showWebMotor, showNavi: $showNavi)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal, 14)
                ActiveCyclingBanner()
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal, 14)

                HStack(alignment: .top) {
                    DynamicBluetoothPill {
                        hubTab = 0
                        showHubSheet = true
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 10) {
                        // 右上角合并双键毛玻璃药丸：[历史 | 圆屏与设置]
                        HStack(spacing: 0) {
                            Button { showHistorySheet = true } label: {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(AppTheme.text)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("行程与历史")

                            Divider().frame(height: 20).opacity(0.45)

                            Button {
                                hubTab = 0
                                showHubSheet = true
                            } label: {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(AppTheme.text)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("圆屏与设置")
                        }
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(AppTheme.stroke.opacity(0.5), lineWidth: 0.8))
                        .shadow(color: Color.black.opacity(0.14), radius: 10, y: 4)

                        // 区域快切（国内高德 ↔ 海外 Apple/Google）+ 定位归中
                        Button {
                            settings.overseasNav.toggle()
                            clearAllHomePlanState()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: settings.overseasNav ? "globe" : "map.fill")
                                    .font(.system(size: 11, weight: .bold))
                                Text(settings.overseasNav ? "海外 · \(settings.overseasProvider.label)" : "国内 · 高德")
                                    .font(.caption2.weight(.bold))
                            }
                            .foregroundColor(AppTheme.text)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().stroke(AppTheme.stroke.opacity(0.45), lineWidth: 0.8))
                            .shadow(color: Color.black.opacity(0.12), radius: 6, y: 2)
                        }
                        .buttonStyle(.plain)

                        Button {
                            LocationService.shared.start()
                            recenterToken += 1
                        } label: {
                            Image(systemName: "location.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(AppTheme.accent)
                                .frame(width: 40, height: 40)
                                .background(.ultraThinMaterial, in: Circle())
                                .overlay(Circle().stroke(AppTheme.stroke.opacity(0.45), lineWidth: 0.8))
                                .shadow(color: Color.black.opacity(0.12), radius: 6, y: 2)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("回到当前位置")
                    }
                }
                .padding(.horizontal, 14)

                Spacer()

                // 3. 底部灵动浮层（三态合一：算路 3 联卡 / 地图选点 2 键卡 / 自由巡航+健身药丸+搜索条）
                VStack(spacing: 10) {
                    if hasActiveRoutePlan {
                        navKitActiveRoutePlanView
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if let poi = droppedPoi {
                        NavKitPoiCard(
                            poi: poi,
                            distanceText: distanceTo(poi.place),
                            isFavorited: favorites.contains(lat: poi.lat, lng: poi.lng),
                            onToggleFavorite: { favorites.toggle(poi.place, overseas: poi.isOverseas) },
                            onNavigate: {
                                let p = poi.place
                                droppedPoi = nil
                                if poi.isOverseas {
                                    ovPickPlace(p)
                                    planOverseas()
                                } else {
                                    choose(p)
                                }
                            },
                            onClose: { withAnimation(.easeOut(duration: 0.2)) { droppedPoi = nil } }
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else {
                        // 悬浮快捷药丸：自由巡航 / 健身骑行 / 粘贴分享
                        HStack(spacing: 8) {
                            Button {
                                cruiseNote = ""
                                if navi.cruising { navi.stopCruise() }
                                else if !needAmapKey(), let err = navi.startCruise() { cruiseNote = err }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: navi.cruising ? "stop.circle.fill" : "steeringwheel")
                                        .font(.caption.weight(.bold))
                                    Text(navi.cruising ? "巡航中 · \(navi.uiSpeed) km/h" : "自由巡航")
                                        .font(.caption.weight(.semibold))
                                        .monospacedDigit()
                                }
                                .foregroundColor(navi.cruising ? .white : AppTheme.text)
                                .padding(.horizontal, 13)
                                .frame(height: 36)
                                .background(
                                    Group {
                                        if navi.cruising {
                                            Capsule().fill(AppTheme.cyan)
                                        } else {
                                            Capsule().fill(.ultraThinMaterial)
                                        }
                                    }
                                )
                                .overlay(Capsule().stroke(AppTheme.stroke.opacity(navi.cruising ? 0 : 0.45), lineWidth: 0.8))
                                .shadow(color: Color.black.opacity(0.12), radius: 8, y: 3)
                            }
                            .buttonStyle(.plain)
                            .disabled(navi.navigating || WebMotorSession.shared.running)

                            Button { showFitnessSheet = true } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "figure.outdoor.cycle")
                                        .font(.caption.weight(.bold))
                                        .foregroundColor(AppTheme.green)
                                    Text("健身骑行")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(AppTheme.text)
                                }
                                .padding(.horizontal, 13)
                                .frame(height: 36)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().stroke(AppTheme.stroke.opacity(0.45), lineWidth: 0.8))
                                .shadow(color: Color.black.opacity(0.12), radius: 8, y: 3)
                            }
                            .buttonStyle(.plain)

                            if !settings.overseasNav {
                                Button { pasteShare() } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "doc.on.clipboard")
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(AppTheme.accent)
                                        Text(shareBusy ? "读取中…" : "粘贴分享")
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(AppTheme.text)
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(height: 36)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .overlay(Capsule().stroke(AppTheme.stroke.opacity(0.45), lineWidth: 0.8))
                                    .shadow(color: Color.black.opacity(0.12), radius: 8, y: 3)
                                }
                                .buttonStyle(.plain)
                                .disabled(shareBusy)
                            }
                            Spacer(minLength: 0)
                        }

                        if !cruiseNote.isEmpty || !shareStatus.isEmpty {
                            Text(!cruiseNote.isEmpty ? cruiseNote : shareStatus)
                                .font(.caption)
                                .foregroundColor(AppTheme.warningText)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.ultraThinMaterial, in: Capsule())
                        }

                        // 底部极简悬浮搜索胶囊（轻点呼出搜索、常用收藏与最近去过）
                        Button {
                            pickingStart = false
                            addingVia = false
                            ovPicking = 0
                            showSearchSheet = true
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(AppTheme.sub)
                                Text(settings.overseasNav ? "搜索海外目的地、地址或收藏…" : "今天，骑向哪里？点地图也可直接选点")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundColor(AppTheme.sub)
                                    .lineLimit(1)
                                Spacer()
                                if !favorites.places.filter({ $0.isOverseas == settings.overseasNav }).isEmpty {
                                    Image(systemName: "star.fill")
                                        .font(.caption)
                                        .foregroundColor(Color(red: 1.0, green: 0.78, blue: 0.16))
                                }
                            }
                            .padding(.horizontal, 16)
                            .frame(height: 54)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(AppTheme.stroke.opacity(0.5), lineWidth: 0.9))
                            .shadow(color: Color.black.opacity(0.16), radius: 14, y: 5)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .frame(maxWidth: wide ? 520 : .infinity)
                .animation(.spring(response: 0.34, dampingFraction: 0.84), value: hasActiveRoutePlan)
                .animation(.spring(response: 0.34, dampingFraction: 0.84), value: droppedPoi != nil)
            }
            .padding(.top, 6)
        }
    }

    @ViewBuilder
    private var navKitActiveRoutePlanView: some View {
        if settings.overseasNav, let end = ovEnd {
            let opts: [NavKitRouteOptionSummary] = ovRoutes.enumerated().map { idx, r in
                var badge = idx == 0 ? "推荐" : ""
                if r.hasTolls { badge = badge.isEmpty ? "含收费" : "\(badge)·收费" }
                else if !r.trafficSegments.isEmpty { badge = "实时路况" }
                return NavKitRouteOptionSummary(
                    id: idx,
                    title: idx == 0 ? "推荐路线" : "方案 \(idx + 1)",
                    durationText: NaviBridge.durText(r.seconds),
                    distanceText: String(format: "%.1f km", (r.cum.last ?? 0) / 1000.0),
                    badgeText: badge,
                    isSelected: idx == ovSelected
                )
            }
            NavKitRoutePlanCard(
                startName: ovStartName,
                destName: end.name,
                viaNames: ovVias.map(\.name),
                calculating: ovBusy,
                statusText: ovMsg,
                options: opts,
                isFavorited: favorites.contains(lat: end.lat, lng: end.lng),
                onSelectOption: { ovSelected = $0 },
                onTapVehiclePill: { showVehiclePickerSheet = true },
                onAddVia: {
                    ovPicking = 3
                    showSearchSheet = true
                },
                onRemoveVia: { idx in
                    if ovVias.indices.contains(idx) {
                        ovVias.remove(at: idx)
                        planOverseas()
                    }
                },
                onSwapEndpoints: {
                    ovSwapEndpoints()
                    if ovEnd != nil { planOverseas() }
                },
                onToggleFavorite: {
                    favorites.toggle(SearchService.Place(name: end.name, address: "", lat: end.lat, lng: end.lng), overseas: true)
                },
                onStartNav: { ovStartNav(simulate: false) },
                onSimulateNav: { ovStartNav(simulate: true) },
                onClose: { clearAllHomePlanState() }
            )
        } else if let d = dest {
            let opts: [NavKitRouteOptionSummary] = navi.routeOptions.enumerated().map { idx, o in
                var badge = o.lights > 0 ? "\(o.lights)灯" : ""
                if o.toll > 0 { badge = badge.isEmpty ? "¥\(o.toll)" : "\(badge)·¥\(o.toll)" }
                return NavKitRouteOptionSummary(
                    id: o.id,
                    title: o.label.isEmpty ? (idx == 0 ? "推荐" : "方案\(idx + 1)") : o.label,
                    durationText: NaviBridge.durText(o.timeS),
                    distanceText: NaviBridge.distText(o.length),
                    badgeText: badge,
                    isSelected: o.id == navi.selectedRouteID
                )
            }
            NavKitRoutePlanCard(
                startName: navi.manualStartName,
                destName: d.name,
                viaNames: navi.vias.map(\.name),
                calculating: navi.calculating,
                statusText: navi.info,
                options: opts,
                isFavorited: favorites.contains(lat: d.lat, lng: d.lng),
                onSelectOption: { navi.select(routeID: $0) },
                onTapVehiclePill: { showVehiclePickerSheet = true },
                onAddVia: {
                    addingVia = true
                    pickingStart = false
                    showSearchSheet = true
                },
                onRemoveVia: { idx in navi.removeVia(at: idx) },
                onSwapEndpoints: { cnSwapEndpoints() },
                onToggleFavorite: { favorites.toggle(d, overseas: false) },
                onStartNav: {
                    navi.uiDestName = d.name
                    navi.start(emulate: false)
                    showNavi = true
                },
                onSimulateNav: {
                    navi.uiDestName = d.name
                    navi.start(emulate: true)
                    showNavi = true
                },
                onClose: { clearAllHomePlanState() }
            )
        }
    }

    /// 地图直点：立落大头针并反地理编码地点名（国内 GCJ→WGS 反编码 + 保留精确 GCJ 算路坐标）
    private func handleHomeMapTap(lat: Double, lng: Double, isOverseas: Bool) {
        guard !hasActiveRoutePlan else { return }
        poiResolveGen += 1
        let gen = poiResolveGen
        let coordText = String(format: "%.4f, %.4f", lat, lng)
        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
            droppedPoi = NavKitDroppedPoi(name: "地图选点", address: coordText, lat: lat, lng: lng, isOverseas: isOverseas, resolving: true)
        }
        let wgs = isOverseas ? (lat: lat, lng: lng) : MapGeo.gcjToWgs(lat, lng)
        CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: wgs.lat, longitude: wgs.lng)) { placemarks, _ in
            DispatchQueue.main.async {
                guard self.poiResolveGen == gen, var cur = self.droppedPoi else { return }
                cur.resolving = false
                if let pm = placemarks?.first {
                    let title = pm.name ?? pm.thoroughfare ?? pm.subLocality ?? "地图选点"
                    let addr = [pm.locality, pm.subLocality, pm.thoroughfare, pm.subThoroughfare]
                        .compactMap { $0 }.joined(separator: " ")
                    cur.name = title
                    if !addr.isEmpty { cur.address = addr }
                }
                self.droppedPoi = cur
            }
        }
    }

    private func clearAllHomePlanState() {
        droppedPoi = nil
        ovInvalidatePlan()
        ovStart = nil; ovStartName = "我的位置"; ovVias = []; ovEnd = nil
        ovMsg = ""; ovPicking = 0
        dest = nil; pickingStart = false; addingVia = false
        shareStatus = ""; query = ""; search.clear()
        navi.clearPlan()
    }

    /// 圆屏与设置中心抽屉（保留全部既有圆屏/表盘/音乐/显示/Key/读秒/电量/调试功能）
    private func navKitHubSheet(wide: Bool) -> some View {
        NavigationView {
            VStack(spacing: 0) {
                Picker("功能分区", selection: $hubTab) {
                    Text("圆屏控制").tag(0)
                    Text("通用与我的").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if hubTab == 0 {
                            deviceTabContent(wide: wide)
                        } else {
                            settingsTabContent(coverCompact: false)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 40)
                }
                .background(AppTheme.bg.ignoresSafeArea())
            }
            .background(AppTheme.bg.ignoresSafeArea())
            .navigationTitle(hubTab == 0 ? "圆屏与表盘" : "设置与我的")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showHubSheet = false }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    /// 极简搜索 + 常用收藏 + 最近去过抽屉（支持选目的地/途经点/起点）
    private var navKitSearchSheet: some View {
        let isVia = settings.overseasNav ? (ovPicking == 3) : addingVia
        let isStart = settings.overseasNav ? (ovPicking == 1) : pickingStart
        let regionFavs = favorites.places.filter { $0.isOverseas == settings.overseasNav }
        let recents = settings.overseasNav ? history.placesOV : history.placesCN

        return NavigationView {
            List {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundColor(AppTheme.sub)
                        TextField(
                            isVia ? "搜索途经点（如加油站、驿站）" : (isStart ? "搜索起点" : "输入目的地名称或地址"),
                            text: $query
                        )
                        .submitLabel(.search)
                        .onSubmit {
                            if !needAmapKey() { search.search(query) }
                        }
                        if !query.isEmpty {
                            Button { query = ""; search.clear() } label: {
                                Image(systemName: "xmark.circle.fill").foregroundColor(AppTheme.sub)
                            }
                            .buttonStyle(.plain)
                        }
                        Button("搜索") {
                            hideKeyboard()
                            if !needAmapKey() { search.search(query) }
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(AppTheme.accent)
                    }
                    if !search.status.isEmpty {
                        Text(search.status).font(.caption).foregroundColor(AppTheme.warningText)
                    }
                }

                if !search.results.isEmpty {
                    Section("搜索结果") {
                        ForEach(search.results.prefix(12)) { p in
                            Button {
                                showSearchSheet = false
                                droppedPoi = nil
                                if settings.overseasNav {
                                    ovPickPlace(p)
                                    if ovEnd != nil { planOverseas() }
                                } else {
                                    choose(p)
                                }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.name).foregroundColor(AppTheme.text).font(.body.weight(.medium))
                                        if !p.address.isEmpty {
                                            Text(p.address).font(.caption).foregroundColor(AppTheme.sub).lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    if let d = distanceTo(p) {
                                        Text(d).font(.caption).foregroundColor(AppTheme.cyan).monospacedDigit()
                                    }
                                }
                            }
                        }
                    }
                }

                if !regionFavs.isEmpty {
                    Section("常用收藏") {
                        ForEach(regionFavs) { fav in
                            Button {
                                showSearchSheet = false
                                droppedPoi = nil
                                if settings.overseasNav {
                                    ovPickPlace(fav.searchPlace)
                                    if ovEnd != nil { planOverseas() }
                                } else {
                                    choose(fav.searchPlace)
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "star.fill").foregroundColor(Color(red: 1.0, green: 0.78, blue: 0.16))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(fav.name).foregroundColor(AppTheme.text)
                                        if !fav.address.isEmpty {
                                            Text(fav.address).font(.caption).foregroundColor(AppTheme.sub).lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                }
                            }
                        }
                    }
                }

                if !recents.isEmpty {
                    Section("最近去过") {
                        ForEach(recents.prefix(10)) { p in
                            Button {
                                showSearchSheet = false
                                droppedPoi = nil
                                if settings.overseasNav {
                                    ovPickPlace(p)
                                    if ovEnd != nil { planOverseas() }
                                } else {
                                    choose(p)
                                }
                            } label: {
                                HStack {
                                    Image(systemName: "clock").foregroundColor(AppTheme.sub)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.name).foregroundColor(AppTheme.text)
                                        if !p.address.isEmpty {
                                            Text(p.address).font(.caption).foregroundColor(AppTheme.sub).lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    if let d = distanceTo(p) {
                                        Text(d).font(.caption).foregroundColor(AppTheme.cyan).monospacedDigit()
                                    }
                                }
                            }
                        }
                    }
                }

                if !settings.overseasNav && !isVia && !isStart {
                    Section("独立专享引擎") {
                        Button {
                            showSearchSheet = false
                            if !independent.running { independent.arrived = false }
                            webMotorForFitness = false
                            independentMode = .motorcycle
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showWebMotor = true }
                        } label: {
                            Label("打开高德摩托车 / 非机动车独立算路页", systemImage: "bicycle")
                                .foregroundColor(AppTheme.accent)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(isVia ? "添加途经点" : (isStart ? "更改起点" : "搜索目的地"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        addingVia = false; pickingStart = false; ovPicking = 0
                        showSearchSheet = false
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    /// 悬浮排量/引擎/避让偏好面板（点算路卡上方「🏍 摩托车 251-400cc · 高德 ›」弹出）
    private var navKitVehiclePickerSheet: some View {
        NavigationView {
            List {
                Section("导航区域与地图引擎") {
                    Picker("导航区域", selection: Binding(
                        get: { settings.overseasNav },
                        set: { v in
                            settings.overseasNav = v
                            clearAllHomePlanState()
                        }
                    )) {
                        Text("国内 · 高德").tag(false)
                        Text("海外 · Apple / Google").tag(true)
                    }
                    .pickerStyle(.segmented)

                    if settings.overseasNav {
                        Picker("海外数据源", selection: Binding(
                            get: { settings.overseasProvider },
                            set: { p in
                                settings.setOverseasProvider(p)
                                if ovEnd != nil { planOverseas() }
                            }
                        )) {
                            Text("Apple 地图").tag(OverseasProvider.apple)
                            Text("Google 地图").tag(OverseasProvider.google)
                        }
                        .pickerStyle(.segmented)
                    } else {
                        Button {
                            showVehiclePickerSheet = false
                            if !independent.running { independent.arrived = false }
                            webMotorForFitness = false
                            independentMode = settings.vehicleProfile == 4 ? .bicycle : .motorcycle
                            if let d = dest {
                                IndependentPlanner.pending = IndependentPlanner.Pending(
                                    start: navi.manualStart.map { MotorPoint(lat: $0.lat, lng: $0.lng, name: navi.manualStartName) },
                                    end: MotorPoint(lat: d.lat, lng: d.lng, name: d.name)
                                )
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showWebMotor = true }
                        } label: {
                            Label("切入高德摩托车 / 非机动车独立算路引擎", systemImage: "arrow.triangle.branch")
                                .foregroundColor(AppTheme.accent)
                        }
                    }
                }

                Section("车型 / 摩托车排量") {
                    ForEach(Settings.vehicleProfileNames.indices, id: \.self) { i in
                        Button {
                            settings.vehicleProfile = i
                        } label: {
                            HStack {
                                Text(Settings.vehicleProfileNames[i])
                                    .foregroundColor(AppTheme.text)
                                Spacer()
                                if settings.vehicleProfile == i {
                                    Image(systemName: "checkmark").foregroundColor(AppTheme.accent)
                                }
                            }
                        }
                    }
                }

                Section("路线避让偏好") {
                    Toggle("不走高速", isOn: $settings.avoidHighway)
                    Toggle("不走收费路", isOn: $settings.avoidTolls)
                    if settings.overseasNav && settings.overseasProvider == .google {
                        Toggle("Google 摩托车路线", isOn: $settings.overseasTwoWheeler)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("车型与路线偏好")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用并重算") {
                        showVehiclePickerSheet = false
                        if settings.overseasNav {
                            if ovEnd != nil { planOverseas() }
                        } else if dest != nil {
                            navi.replan()
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 5 个 Tab（导航 / 行程 / 健身 / 圆屏 / 我的）

enum TabSpec {
    static let count = 5
    static let titles = ["导航", "行程", "健身", "圆屏", "我的"]
    static let icons = ["location.north", "map", "figure.outdoor.cycle", "circle.circle", "person"]
    static let fillIcons = ["location.north.fill", "map.fill", "figure.outdoor.cycle", "circle.circle.fill", "person.fill"]
}

/// 延后构建 NavigationLink destination，避免 Path A 预建 Tab 时立刻展开重视图。
private struct LazyView<Content: View>: View {
    let build: () -> Content
    init(_ build: @autoclosure @escaping () -> Content) { self.build = build }
    var body: some View { build() }
}

/// 圆屏设置预选分页：本地 @State，禁止在父视图 onAppear 里改 roundSettingsTab（首帧易闪退）。
private struct RoundSettingsPrefillPage<Content: View>: View {
    @State private var tab: Int
    private let content: (Binding<Int>) -> Content

    init(initialTab: Int, @ViewBuilder content: @escaping (Binding<Int>) -> Content) {
        _tab = State(initialValue: initialTab)
        self.content = content
    }

    var body: some View { content($tab) }
}

/// Path A：监听主 ScrollView 几何，在触底（含回弹）/ 上滑 / 回顶时把底栏切到 `.never`（展开四键）；
/// 中部下滚再切回 `.onScrollDown`。纯 `.onScrollDown` 不会在触底自动展开（HIG 只保证回顶/点 Tab）。
private struct PathATabMinimizeScrollMirror: ViewModifier {
    var enabled: Bool
    @Binding var preferMinimize: Bool

    private struct Probe: Equatable {
        var y: CGFloat
        var maxY: CGFloat
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            if #available(iOS 18.0, *) {
                content
                    .scrollBounceBehavior(.always)
                    .onScrollGeometryChange(for: Probe.self) { geo in
                        let insetTop = geo.contentInsets.top
                        let insetBottom = geo.contentInsets.bottom
                        let y = geo.contentOffset.y + insetTop
                        let maxY = max(0, geo.contentSize.height + insetTop + insetBottom - geo.containerSize.height)
                        return Probe(y: y, maxY: maxY)
                    } action: { old, new in
                        let nearTop = new.y <= 12
                        // 触底或底部 rubber-band（y 可略超 maxY）
                        let nearBottom = new.maxY <= 0 || new.y >= new.maxY - 16
                        let goingUp = new.y < old.y - 1.5
                        let goingDown = new.y > old.y + 1.5
                        let expand = nearTop || nearBottom || goingUp
                        let nextPreferMinimize = expand ? false : (goingDown ? true : preferMinimize)
                        if nextPreferMinimize != preferMinimize {
                            preferMinimize = nextPreferMinimize
                        }
                    }
            } else {
                content
            }
        } else {
            content
        }
    }
}

// MARK: - 导航条位置：底部横条 / 右侧竖栏（iPhone Duo 折叠屏适配）

/// 用户偏好：0 自动，1 始终底部，2 始终右侧竖栏（「圆屏设置」里改）
enum TabPlacement: Int, CaseIterable {
    case auto = 0, bottom = 1, right = 2
    var name: String {
        switch self {
        case .auto: return "自动"
        case .bottom: return "底部"
        case .right: return "右侧"
        }
    }
}

/// 当前该把导航条放哪：外屏竖排右侧；展开横屏竖排右侧（苹果 Duo 规范：内屏横屏 bars 竖直）；
/// 展开竖屏 / 普通机型横排底部（内屏竖屏空间足够，bars 回归水平）
enum TabLayout {
    /// 宽屏（展开态、iPad）：内容限宽居中，别拉得太宽
    static func isWide(size: CGSize, hSizeClass: UserInterfaceSizeClass?) -> Bool {
        if let h = hSizeClass, h == .regular { return true }
        return min(size.width, size.height) >= 600
    }

    /// 当前 window 所在的物理屏幕（苹果 Duo 规范：避免直接引用 UIScreen.main，从 window scene 动态取）
    static var sceneScreen: UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.screen
            ?? UIScreen.main   // iOS 26 及以下兜底
    }

    /// 是否竖排在右侧：外屏（合盖两种形态）+ 内屏横屏（regular 宽 + 横向）
    static func useSideRail(size: CGSize, hSizeClass: UserInterfaceSizeClass?, placement: Int) -> Bool {
        switch TabPlacement(rawValue: placement) ?? .auto {
        case .bottom: return false
        case .right: return true
        case .auto: break
        }
        // 内屏横屏：苹果 Duo 规范——内屏横屏时导航条 / 工具条竖排贴侧边，竖屏才回水平
        if let h = hSizeClass, h == .regular { return size.width > size.height }
        let screen = sceneScreen
        let panelWidth = (screen?.nativeBounds.width ?? 0) / (screen?.nativeScale ?? 1)
        guard size.width > 0, panelWidth > 0 else { return false }
        // 外屏形态一：窗口明显小于物理面板 —— Duo 合盖时系统在外屏右侧留一条
        // 状态栏（时间 + 连接状态），App 窗口只有面板左边一块（466 面板 / 381 窗口 ≈ 1.22）
        if panelWidth / size.width > 1.15 { return true }
        // 外屏形态二：窗口铺满整块外屏 —— 外屏是“矮胖”竖屏（约 466×678），
        // 普通直板 iPhone 没有这种尺寸（17 是 393×852，Pro Max 是 440×956，都更瘦长）
        if size.width >= 430 && size.height <= 700 { return true }
        return false
    }
}

// MARK: - 导航中横幅（独立观察，避免 5Hz 推算拖着整页重绘）

struct ActiveNavigationBanner: View {
    @ObservedObject private var navi = NaviBridge.shared
    @ObservedObject private var independent = WebMotorSession.shared
    @Binding var showWebMotor: Bool
    @Binding var showNavi: Bool

    var body: some View {
        Group {
            if navi.navigating || independent.running {
                let isFitnessRoute = independent.running && independent.fitnessCyclingActive
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(isFitnessRoute ? "健身路线骑行中" : "导航继续运行中").bold()
                        Text(independent.running ? independent.instruction : "\(navi.uiDir) · \(navi.uiDist) 米")
                            .font(.caption).lineLimit(1)
                    }
                    Spacer()
                    GlassChip(title: isFitnessRoute ? "回到骑行" : "回到导航",
                              icon: isFitnessRoute ? "figure.outdoor.cycle" : "arrow.triangle.turn.up.right.circle",
                              tint: isFitnessRoute ? AppTheme.green : ContentView.pink) {
                        if independent.running { showWebMotor = true } else { showNavi = true }
                    }
                }
                .padding(12)
                .background(ContentView.card)
                .foregroundColor(AppTheme.text)
            }
        }
    }
}

// MARK: - 小组件

struct CardView<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18).fill(ContentView.card))
    }
}

/// 一条路线的对比卡片：标签、时间、距离 · 红绿灯 · 收费
struct RouteCard: View {
    let option: NaviBridge.RouteOption
    let selected: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(option.label).font(.caption).foregroundColor(selected ? AppTheme.accent : ContentView.sub).lineLimit(1)
            Text(NaviBridge.durText(option.timeS)).font(.headline).foregroundColor(AppTheme.text).lineLimit(1).minimumScaleFactor(0.7)
            Text(NaviBridge.distText(option.length) + (option.lights > 0 ? " · \(option.lights)灯" : "") + (option.toll > 0 ? " · ¥\(option.toll)" : ""))
                .font(.caption2).foregroundColor(ContentView.sub).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(selected ? AppTheme.accentSoft : ContentView.bg))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? AppTheme.accent : Color.clear, lineWidth: selected ? 2 : 0))
        .contentShape(Rectangle())
    }
}

/// 收起键盘
func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// 0.16.2.215：海外目的地实景街景预览（Apple Look Around 优先 + Google Street View Static API 自动兜底）
/// - 出国插当地卡时优先显示 Apple Look Around 360° 实景（免费免 Key）；
/// - 国内卡/地区受限或 Apple 无覆盖时，若已填 Google Key，自动走 HTTPS 请求 Google Street View（免费 /metadata 预检 → 拉高清实景图，点击可全屏放大）。
struct OverseasLookAroundCard: View {
    let lat: Double
    let lng: Double
    let name: String

    @State private var appleSceneObj: Any? = nil
    @State private var googleImage: UIImage? = nil
    @State private var googleDate: String = ""
    @State private var statusNote: String = ""
    @State private var showFullGoogle = false
    @State private var loading = true   // 0.16.2.220（UI-4）：骨架占位，高度不跳变

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if #available(iOS 16.0, *), let scene = appleSceneObj as? MKLookAroundScene {
                HStack(spacing: 5) {
                    Image(systemName: "binoculars.fill").font(.caption2).foregroundColor(ContentView.cyan)
                    Text("目的地实景街景（Apple Look Around）")
                        .font(.caption2.weight(.semibold)).foregroundColor(ContentView.sub)
                    Spacer()
                }
                LookAroundSceneView(scene: scene)
                    .frame(height: 126)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                        .stroke(ContentView.stroke.opacity(0.5), lineWidth: 1))
            } else if let img = googleImage {
                HStack(spacing: 5) {
                    Image(systemName: "binoculars.fill").font(.caption2).foregroundColor(ContentView.cyan)
                    Text(googleDate.isEmpty ? "目的地实景街景（Google Street View）" : "目的地实景街景（Google · \(googleDate)）")
                        .font(.caption2.weight(.semibold)).foregroundColor(ContentView.sub)
                    Spacer()
                    Text("点击放大").font(.caption2).foregroundColor(ContentView.cyan)
                }
                Button { showFullGoogle = true } label: {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(height: 126)
                        .frame(maxWidth: .infinity)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(ContentView.stroke, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $showFullGoogle) {
                    NavigationView {
                        ZStack {
                            Color.black.ignoresSafeArea()
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFit()
                        }
                        .navigationTitle(name.isEmpty ? "目的地街景" : name)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("关闭") { showFullGoogle = false }
                            }
                        }
                    }
                }
            } else if loading {
                // 骨架占位 126pt（与街景图同高），加载完成不顶走下方内容
                RoundedRectangle(cornerRadius: AppTheme.radiusControl, style: .continuous)
                    .fill(AppTheme.sunken)
                    .frame(height: 126)
                    .overlay(
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在加载目的地街景…").font(.footnote).foregroundColor(ContentView.sub)
                        }
                    )
                    .accessibilityLabel("正在加载目的地街景")
            } else if !statusNote.isEmpty {
                Text(statusNote)
                    .font(.caption)
                    .foregroundColor(ContentView.sub)
            }
        }
        .task(id: "\(lat),\(lng)") {   // 0.16.2.220（L10）：task id 不含 Key 前缀，避免进日志
            loading = true
            defer { loading = false }
            appleSceneObj = nil
            googleImage = nil
            googleDate = ""
            statusNote = ""

            // 1) 优先尝试 Apple Look Around（iOS 16+）
            if #available(iOS 16.0, *) {
                let req = MKLookAroundSceneRequest(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng))
                if let s = try? await req.scene {
                    appleSceneObj = s
                    return
                }
            }

            // 2) 自动兜底 Google Street View Static API（不受国内 SIM 卡 MapKit 限制）
            let key = Settings.shared.googleKeyInUse
            guard !key.isEmpty else {
                statusNote = "实景街景：Apple 暂无覆盖（填写 Google Key 可启用 Google 街景兜底）"
                return
            }
            let locStr = String(format: "%.6f,%.6f", lat, lng)
            // 0.16.2.220（L10）：URLComponents 拼参，Key 不进手写 URL 字符串/日志
            var metaComp = URLComponents(string: "https://maps.googleapis.com/maps/api/streetview/metadata")
            metaComp?.queryItems = [
                .init(name: "location", value: locStr),
                .init(name: "radius", value: "80"),
                .init(name: "source", value: "outdoor"),
                .init(name: "key", value: key),
            ]
            guard let metaURL = metaComp?.url else { return }
            do {
                var metaReq = URLRequest(url: metaURL)
                metaReq.timeoutInterval = 10
                let (metaData, metaResp) = try await URLSession.shared.data(for: metaReq)
                let metaCode = (metaResp as? HTTPURLResponse)?.statusCode ?? 0
                guard metaCode == 200,
                      let j = try? JSONSerialization.jsonObject(with: metaData) as? [String: Any] else {
                    statusNote = "实景街景：Google 街景请求失败(\(metaCode))"
                    return
                }
                let st = (j["status"] as? String) ?? ""
                if st == "REQUEST_DENIED" {
                    statusNote = "实景街景：请在 Google 控制台启用 Street View Static API"
                    return
                }
                guard st == "OK" else {
                    statusNote = "实景街景：该目的地附近暂无街景覆盖"
                    return
                }
                let dateStr = (j["date"] as? String) ?? ""
                var imgComp = URLComponents(string: "https://maps.googleapis.com/maps/api/streetview")
                imgComp?.queryItems = [
                    .init(name: "size", value: "640x320"),
                    .init(name: "scale", value: "2"),
                    .init(name: "fov", value: "95"),
                    .init(name: "location", value: locStr),
                    .init(name: "radius", value: "80"),
                    .init(name: "source", value: "outdoor"),
                    .init(name: "return_error_code", value: "true"),
                    .init(name: "key", value: key),
                ]
                guard let imgURL = imgComp?.url else { return }
                var imgReq = URLRequest(url: imgURL)
                imgReq.timeoutInterval = 12
                let (imgData, imgResp) = try await URLSession.shared.data(for: imgReq)
                if (imgResp as? HTTPURLResponse)?.statusCode == 200, let ui = UIImage(data: imgData) {
                    googleDate = dateStr
                    googleImage = ui
                } else {
                    statusNote = "实景街景：Google 街景图拉取失败"
                }
            } catch {
                if !Task.isCancelled {
                    statusNote = "实景街景：网络请求超时"
                }
            }
        }
    }
}

@available(iOS 16.0, *)
private struct LookAroundSceneView: UIViewControllerRepresentable {
    let scene: MKLookAroundScene
    func makeUIViewController(context: Context) -> MKLookAroundViewController {
        let vc = MKLookAroundViewController(scene: scene)
        vc.isNavigationEnabled = false
        vc.showsRoadLabels = false
        vc.badgePosition = .bottomTrailing
        return vc
    }
    func updateUIViewController(_ vc: MKLookAroundViewController, context: Context) {
        if vc.scene !== scene { vc.scene = scene }
    }
}
