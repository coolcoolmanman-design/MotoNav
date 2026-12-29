import SwiftUI
import UIKit
import Foundation

/// 圆屏 Tab：连接卡（产品正视 PNG）+ 圆屏显示 / 圆屏设置入口 + 胎压全字段。
/// 第一卡：b7 无「圆屏导航」+ 电量/连接/CTA 同行；0.15.33 标题同「胎压监测」主色字号，CTA 略左、设备图仅右移（不改 DevicePuckHero 位图）。
/// 0.16.2.119 / FO-282：Option A — 全宽「换一块圆屏」→ sheet「选择圆屏」（BleLink list/pick；自 0.16.2.117 重合入）。
/// 0.16.2.122 / FO-287：sheet 分「历史设备」+「附近发现」；历史点按热切换，无需杀进程。
struct DeviceConnectionCard<DisplayDest: View, SystemDest: View>: View {
    @ObservedObject var ble = BleLink.shared
    @ObservedObject var navi = NaviBridge.shared
    @ObservedObject var map = MapFeeder.shared
    @ObservedObject var settings = Settings.shared
    @ObservedObject private var connectAnim = ConnectAnimationCoordinator.shared
    @State private var showScreens = false
    @ViewBuilder var displayDestination: () -> DisplayDest
    @ViewBuilder var systemDestination: () -> SystemDest

    /// 当前绑定的圆屏 UUID（`ble_peripheral`），用于 sheet 标「当前已连接」。
    private var boundScreenId: UUID? {
        guard let s = UserDefaults.standard.string(forKey: "ble_peripheral") else { return nil }
        return UUID(uuidString: s)
    }

    /// 附近发现：排除已在历史里的，避免与历史区重复。
    private var nearbyScreens: [BleLink.ScreenChoice] {
        let hist = Set(ble.screenHistory.map(\.id))
        return ble.availableScreens.filter { !hist.contains($0.id) }
    }

    var body: some View {
        CardView {
            HStack(alignment: .center, spacing: 6) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("导航屏")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(AppTheme.text)
                    Text(ble.peripheralName ?? "VELO")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundColor(AppTheme.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)

                    // b7：设备电量 + 连接信息 + 断开/连接 同一行；CTA 略左贴状态
                    HStack(spacing: 8) {
                        Text("设备电量 \(ble.batteryPercent.map { "\($0)%" } ?? "—")")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundColor(AppTheme.text)
                            .lineLimit(1)
                            .layoutPriority(1)
                        HStack(spacing: 5) {
                            Circle()
                                .fill(ble.isReady ? AppTheme.green : AppTheme.amber)
                                .frame(width: 8, height: 8)
                            Text(ble.isReady ? "已连接" : "未连接")
                                .font(.caption.weight(.medium))
                                .foregroundColor(ble.isReady ? AppTheme.green : AppTheme.sub)
                                .lineLimit(1)
                        }
                        GlassChip(
                            title: ble.isReady ? "断开" : "连接",
                            tint: ble.isReady ? nil : AppTheme.accent,
                            compact: true
                        ) {
                            if ble.isReady { ble.disconnect() }
                            else { connectAnim.connectManually() }
                        }
                        .offset(x: -6)
                        Spacer(minLength: 0)
                    }

                    if navi.navigating {
                        Text("导航中：\(navi.uiDir) \(navi.uiDist) 米 · \(navi.uiSpeed) km/h")
                            .font(.footnote)
                            .foregroundColor(AppTheme.accent)
                    }
                    Text("小地图：\(map.shortStatus) · \(Settings.themeName(settings.theme))")
                        .font(.caption2)
                        .foregroundColor(AppTheme.sub)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // 0.15.35：软椭圆接触影（禁方形阴影板）+ 设备略左移加大右侧留白；不换 DevicePuckHero 位图
                ZStack(alignment: .bottom) {
                    Image("GroundShadow")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 118, height: 26)
                        .offset(y: 4)
                        .opacity(0.55)
                        .blendMode(.multiply)
                    Image("DevicePuckHero")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 128, height: 144)
                }
                .frame(width: 132, height: 158)
                .offset(x: -4)
            }

            // FO-278/282 Option A：全宽主按钮「换一块圆屏」→ 选择圆屏 sheet
            VStack(spacing: 8) {
                GlassButton(title: "换一块圆屏", style: .prominent) {
                    showScreens = true
                }
                Text("扫描附近圆屏并选择连接")
                    .font(.caption)
                    .foregroundColor(AppTheme.sub)
                    .frame(maxWidth: .infinity)
            }
            .padding(.top, 4)

            Divider().opacity(0.35)

            HStack(spacing: 0) {
                NavigationLink(destination: displayDestination()) {
                    deviceQuickLinkLabel("圆屏显示", "sun.max")
                }
                .buttonStyle(.plain)
                Divider().frame(height: 28).opacity(0.35)
                NavigationLink(destination: systemDestination()) {
                    deviceQuickLinkLabel("圆屏设置", "gearshape")
                }
                .buttonStyle(.plain)
            }
        }
        .sheet(isPresented: $showScreens) {
            screenPickerSheet
        }
    }

    private var screenPickerSheet: some View {
        NavigationView {
            List {
                Section {
                    if ble.screenHistory.isEmpty {
                        Text("连接过的圆屏会出现在这里")
                            .foregroundColor(AppTheme.sub)
                    }
                    ForEach(ble.screenHistory) { entry in
                        Button {
                            pickScreen(entry.id)
                        } label: {
                            historyRow(entry)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("历史设备")
                }

                Section {
                    if nearbyScreens.isEmpty {
                        Text(ble.availableScreens.isEmpty
                             ? "正在搜索附近圆屏…"
                             : "附近暂无新圆屏")
                            .foregroundColor(AppTheme.sub)
                    }
                    ForEach(nearbyScreens) { screen in
                        Button {
                            pickScreen(screen.id)
                        } label: {
                            nearbyRow(screen)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("附近发现")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("历史设备可直接点按连接，无需断开杀进程；附近为实时 BLE 扫描。")
                        Text("选定后将断开当前连接并绑定新圆屏。")
                    }
                    .font(.caption)
                    .foregroundColor(AppTheme.sub)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("选择圆屏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showScreens = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("重新搜索") { ble.beginScreenSelection() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear { ble.beginScreenSelection() }
        .onDisappear { ble.endScreenSelection() }
    }

    private func pickScreen(_ id: UUID) {
        if id == boundScreenId, ble.isReady {
            showScreens = false
            return
        }
        ble.selectScreen(id)
        showScreens = false
        connectAnim.connectAutomatically()
    }

    private func historyRow(_ entry: BleLink.ScreenHistoryEntry) -> some View {
        let isCurrent = entry.id == boundScreenId && ble.isReady
        return HStack(spacing: 12) {
            Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 22))
                .foregroundColor(isCurrent ? AppTheme.accent : AppTheme.stroke)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.body.weight(.semibold))
                    .foregroundColor(AppTheme.text)
                Text(isCurrent
                     ? "当前已连接"
                     : "上次连接 · \(Self.relativeConnected(entry.lastConnectedAt)) · 点按连接")
                    .font(.caption)
                    .foregroundColor(isCurrent ? AppTheme.green : AppTheme.sub)
            }
            Spacer(minLength: 0)
            if !isCurrent {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(AppTheme.sub)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func nearbyRow(_ screen: BleLink.ScreenChoice) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "circle")
                .font(.system(size: 22))
                .foregroundColor(AppTheme.stroke)
            VStack(alignment: .leading, spacing: 2) {
                Text(screen.name)
                    .font(.body.weight(.semibold))
                    .foregroundColor(AppTheme.text)
                Text("附近发现")
                    .font(.caption)
                    .foregroundColor(AppTheme.sub)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundColor(AppTheme.sub)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private static func relativeConnected(_ date: Date) -> String {
        let s = Int(Date().timeIntervalSince(date))
        if s < 60 { return "刚刚" }
        if s < 3600 { return "\(s / 60) 分钟前" }
        if s < 86_400 { return "\(s / 3600) 小时前" }
        let days = s / 86_400
        if days == 1 {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "zh_CN")
            fmt.dateFormat = "昨天 HH:mm"
            return fmt.string(from: date)
        }
        if days < 7 { return "\(days) 天前" }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "M月d日"
        return fmt.string(from: date)
    }

    private func deviceQuickLinkLabel(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold))
            Text(title).font(.subheadline.weight(.medium))
        }
        .foregroundColor(AppTheme.accent)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

/// 电子吧唧卡：单图；「选择图片」≠「上传图片」；自选自由宽高比裁切后居中方裁 466×466；bulk type 7 ver=1。
/// 部署目标 iOS 15：用 UIImagePickerController，不用 PhotosPicker / iOS 17 onChange。
struct DeviceBadgeCard: View {
    @ObservedObject var badge = BadgeBridge.shared
    @ObservedObject var ble = BleLink.shared
    @ObservedObject var btext = BadgeTextBridge.shared
    @State private var showPicker = false
    @State private var showCrop = false

    var body: some View {
        CardView {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("电子吧唧")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(AppTheme.text)
                    // musicA.18 显示模式：静图 / 文字滚动
                    Picker("模式", selection: $btext.textMode) {
                        Text("图片").tag(false)
                        Text("文字滚动").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .padding(.bottom, 2)

                    if btext.textMode {
                        badgeTextSection
                    } else {
                        badgeImageSection
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                badgePreviewRing
            }
        }
        .sheet(isPresented: $showPicker) {
            BadgeImagePicker { img in
                showPicker = false
                if let img { badge.selectImage(img) }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showCrop) {
            if let source = badge.sourceImage {
                BadgeCropEditor(
                    source: source,
                    initialMode: badge.cropMode,
                    initialCrop: badge.normalizedCrop
                        ?? (badge.cropMode == .manualRegion
                            ? BadgeBridge.defaultFreeCrop(for: source)
                            : BadgeBridge.defaultNormalizedCrop(for: source)),
                    onCancel: { showCrop = false },
                    onDone: { mode, norm in
                        showCrop = false
                        badge.applyCrop(mode: mode, normalizedCrop: norm)
                    }
                )
            } else {
                Text("无可裁切图片").padding()
            }
        }
    }

    /// musicA.18 文字滚动：输入 + 字号 + 颜色 + 上传。
    private var badgeTextSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("圆屏横向滚动显示，支持中文")
                .font(.footnote)
                .foregroundColor(AppTheme.sub)
            TextField("输入滚动文字…", text: $btext.badgeText)
                .font(.subheadline)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AppTheme.sunken))
                .foregroundColor(AppTheme.text)
            HStack(spacing: 8) {
                Text("字号")
                    .font(.footnote)
                    .foregroundColor(AppTheme.sub)
                ForEach(0..<5, id: \.self) { i in
                    Button {
                        btext.textSizeIdx = i
                    } label: {
                        Text(BadgeTextBridge.sizeLabels[i])
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 8)
                                .fill(btext.textSizeIdx == i ? AppTheme.accent : AppTheme.sunken))
                            .foregroundColor(btext.textSizeIdx == i ? .white : AppTheme.text)
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 8) {
                Text("颜色")
                    .font(.footnote)
                    .foregroundColor(AppTheme.sub)
                ForEach(BadgeTextBridge.textColors.indices, id: \.self) { i in
                    Button {
                        btext.textColorIdx = i
                    } label: {
                        Circle()
                            .fill(Color(BadgeTextBridge.textColors[i]))
                            .frame(width: 24, height: 24)
                            .overlay(Circle().stroke(
                                btext.textColorIdx == i ? AppTheme.accent : Color.clear,
                                lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                }
            }
            Button { btext.uploadTextToDevice() } label: {
                Text("上传文字")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(!btext.badgeText.isEmpty && ble.isReady ? AppTheme.accent : AppTheme.accent.opacity(0.45)))
            }
            .buttonStyle(.plain)
            .disabled(btext.badgeText.trimmingCharacters(in: .whitespaces).isEmpty || !ble.isReady)
            if !btext.textStatus.isEmpty {
                Text(btext.textStatus).font(.caption).foregroundColor(AppTheme.sub)
            }
            if !ble.isReady {
                Text("连接圆屏后上传；吧唧页（主屏上划）即横向滚动。")
                    .font(.caption2)
                    .foregroundColor(AppTheme.sub)
            }
        }
    }

    private var badgeImageSection: some View {
        VStack(alignment: .leading, spacing: 8) {
                    if !badge.hasImage {
                        Text("圆屏静图展示")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.text)
                        Text("先选择图片，再上传到设备。主屏上划查看。")
                            .font(.footnote)
                            .foregroundColor(AppTheme.sub)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(badge.pushed ? "已上传 · 圆裁预览" : "已选择 · 圆裁预览")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.text)
                        Text("与设备电子吧唧页一致。未导航时主屏上划查看。")
                            .font(.footnote)
                            .foregroundColor(AppTheme.sub)
                            .fixedSize(horizontal: false, vertical: true)
                        if badge.pushed {
                            Label("已推送到圆屏", systemImage: "checkmark.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(AppTheme.green)
                        } else if !badge.status.isEmpty {
                            Text(badge.status)
                                .font(.caption)
                                .foregroundColor(AppTheme.sub)
                        }
                    }

                    HStack(spacing: 8) {
                        Button { showPicker = true } label: {
                            Text(badge.hasImage ? "更换图片" : "选择图片")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(AppTheme.text)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(AppTheme.sunken)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(badge.transferring)

                        Button { badge.uploadToDevice() } label: {
                            Text("上传图片")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(badge.hasImage && ble.isReady ? AppTheme.accent : AppTheme.accent.opacity(0.45))
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(!badge.hasImage || badge.transferring || !ble.isReady)
                    }

                    HStack(spacing: 8) {
                        Button { showCrop = true } label: {
                            Text("裁切")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(AppTheme.text)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(AppTheme.sunken)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(!badge.hasImage || badge.transferring)

                        if badge.hasImage {
                            Button { badge.clearImage() } label: {
                                Text("清除")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(AppTheme.sub)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(AppTheme.sunken.opacity(0.6))
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(badge.transferring)
                        }
                    }

                    if !ble.isReady {
                        Text("可先选图预览；连接圆屏后再点「上传图片」")
                            .font(.caption2)
                            .foregroundColor(AppTheme.sub)
                    }
        }
    }

    private var badgePreviewRing: some View {
        ZStack {
            Ellipse()
                .fill(Color.black.opacity(0.18))
                .frame(width: 78, height: 14)
                .blur(radius: 3)
                .offset(y: 48)
            Circle()
                .stroke(Color.dynamic(
                    light: UIColor(white: 0.72, alpha: 1),
                    dark: UIColor(white: 0.55, alpha: 1)), lineWidth: 3)
                .frame(width: 92, height: 92)
            if let img = badge.previewImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 84, height: 84)
                    .clipShape(Circle())
            } else {
                Circle()
                    .fill(AppTheme.sunken)
                    .frame(width: 84, height: 84)
                    .overlay(
                        Image(systemName: "plus")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundColor(AppTheme.sub)
                    )
            }
            if badge.transferring {
                ProgressView()
                    .progressViewStyle(.circular)
            }
        }
        .frame(width: 96, height: 104)
        .padding(.top, 2)
    }
}

/// iOS 15–compatible album picker for 电子吧唧.
private struct BadgeImagePicker: UIViewControllerRepresentable {
    var onPick: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .photoLibrary
        p.allowsEditing = false
        p.delegate = context.coordinator
        return p
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onPick: (UIImage?) -> Void
        init(onPick: @escaping (UIImage?) -> Void) { self.onPick = onPick }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onPick(nil) }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onPick(info[.originalImage] as? UIImage)
        }
    }
}

/// 待机壁纸卡（musicA.17 自定义开机背景，musicA.21 迁入「圆屏设置」并改名）：选图 → 推送 bulk type 8；持久化 = 开机连 App 自动重推。
struct DeviceBackgroundCard: View {
    /// true = 嵌在「圆屏设置」卡里，不再自带 CardView 外壳
    var embedded = false
    @ObservedObject var bg = BackgroundBridge.shared
    @ObservedObject var ble = BleLink.shared
    @ObservedObject var settings = Settings.shared          // musicA.37 预设动态背景
    @State private var showPicker = false
    @State private var showCrop = false

    var body: some View {
        Group {
            if embedded { core } else { CardView { core } }
        }
        .sheet(isPresented: $showPicker) {
            BadgeImagePicker { img in
                showPicker = false
                if let img { bg.selectImage(img) }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showCrop) {
            if let source = bg.sourceImage {
                BadgeCropEditor(
                    source: source,
                    initialMode: bg.cropMode,
                    initialCrop: bg.normalizedCrop
                        ?? (bg.cropMode == .manualRegion
                            ? BadgeBridge.defaultFreeCrop(for: source)
                            : BadgeBridge.defaultNormalizedCrop(for: source)),
                    onCancel: { showCrop = false },
                    onDone: { mode, norm in
                        showCrop = false
                        bg.applyCrop(mode: mode, normalizedCrop: norm)
                    }
                )
            } else {
                Text("无可裁切图片").padding()
            }
        }
    }

    private var core: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("待机壁纸")
                    .font(.body.weight(.regular))
                    .foregroundColor(AppTheme.text)
                Text(bg.hasImage
                     ? (bg.pushed ? "已推送到圆屏 · 每次开机连 App 自动重推" : "已选择 · 连接圆屏后自动重推")
                     : "把相册图片设为待机页背景；圆形预览与圆屏一致。")
                    .font(.footnote)
                    .foregroundColor(AppTheme.sub)
                    .fixedSize(horizontal: false, vertical: true)
                if !bg.status.isEmpty {
                    Text(bg.status).font(.caption).foregroundColor(AppTheme.sub)
                }
                HStack(spacing: 8) {
                    Button { showPicker = true } label: {
                        Text(bg.hasImage ? "更换图片" : "选择图片")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.text)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppTheme.sunken))
                    }
                    .buttonStyle(.plain)
                    .disabled(bg.transferring)

                    Button { bg.pushToDevice() } label: {
                        Text("推送到圆屏")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(bg.hasImage && ble.isReady ? AppTheme.accent : AppTheme.accent.opacity(0.45)))
                    }
                    .buttonStyle(.plain)
                    .disabled(!bg.hasImage || bg.transferring || !ble.isReady)
                }
                HStack(spacing: 8) {
                    Button { showCrop = true } label: {
                        Text("裁切")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.text)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppTheme.sunken))
                    }
                    .buttonStyle(.plain)
                    .disabled(!bg.hasImage || bg.transferring)

                    if bg.hasImage {
                        Button { bg.clearImage() } label: {
                            Text("恢复默认")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(AppTheme.sub)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppTheme.sunken.opacity(0.6)))
                        }
                        .buttonStyle(.plain)
                        .disabled(bg.transferring)
                    }
                }
                // musicA.40 动态背景：始终深色；删除昼夜自动切换
                Divider().padding(.vertical, 2)
                HStack {
                    Text("动态背景")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(AppTheme.text)
                    Spacer()
                    Toggle("", isOn: $settings.dynBgOn).labelsHidden().tint(AppTheme.accent)
                }
                Picker("风格", selection: $settings.dynBgStyle) {
                    ForEach(Settings.dynBgNames.indices, id: \.self) { i in Text(Settings.dynBgNames[i]).tag(i) }
                }.tint(AppTheme.accent)
                Picker("漂移速度", selection: $settings.dynBgSpeedIdx) {
                    ForEach(Settings.dynBgSpeedNames.indices, id: \.self) { i in Text(Settings.dynBgSpeedNames[i]).tag(i) }
                }.pickerStyle(.segmented)
                Text("辉光类风格始终深色；「像素夜景/白天」同构图手动选；「申花体育场」为白天草坪看台像素场景（与申花中央动画叠用）。地图夜间配色仍由「圆屏显示」控制。")
                    .font(.caption2).foregroundColor(AppTheme.sub)
                Text("方案 A：自定义壁纸与动态背景在「① 动效与壁纸」表盘全屏生效（可一键切「纯壁纸无遮挡」与文字暗角保护）；其他 11 款表盘保持纯黑 OLED 质感。")
                    .font(.caption2).foregroundColor(AppTheme.sub)
                Text(bg.hasImage
                     ? "已上传自定义壁纸：动态背景暂停但保留已选风格，点「恢复默认」自动恢复。"
                     : "8 种风格预览在右上圆屏；选「现有静态」零额外开销。")
                    .font(.caption2).foregroundColor(bg.hasImage ? .orange : AppTheme.sub)
                Text(settings.dynBgStatus).font(.caption).foregroundColor(AppTheme.sub)
                Text("持久化方式：开机连 App 自动重推（掉电不丢）。App 本地保留最后一次选的图。")
                    .font(.caption2).foregroundColor(AppTheme.sub)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            backgroundPreview
        }
    }

    private var backgroundPreview: some View {
        ZStack {
            Ellipse()
                .fill(Color.black.opacity(0.18))
                .frame(width: 78, height: 14)
                .blur(radius: 3)
                .offset(y: 48)
            Circle()
                .stroke(Color.dynamic(
                    light: UIColor(white: 0.72, alpha: 1),
                    dark: UIColor(white: 0.55, alpha: 1)), lineWidth: 3)
                .frame(width: 92, height: 92)
            if let img = bg.previewImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 84, height: 84)
                    .clipShape(Circle())
            } else {
                // musicA.37：没有自定义图片时，右上圆屏显示该风格当前帧（会缓慢漂移）
                DynamicBgDial(style: settings.dynBgStyle, on: settings.dynBgOn,
                              night: true,
                              speedIdx: settings.dynBgSpeedIdx)
                    .frame(width: 84, height: 84)
                    .clipShape(Circle())
                    .overlay(
                        Image(systemName: "photo")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundColor(AppTheme.sub)
                            .opacity((!settings.dynBgOn || settings.dynBgStyle == 0) ? 1 : 0)
                    )
            }
            if bg.transferring {
                ProgressView().progressViewStyle(.circular)
            }
        }
        .frame(width: 96, height: 104)
        .padding(.top, 2)
    }
}

/// musicA.37 右上圆屏预览：没上传自定义壁纸时画「当前选中风格的当前帧」。
/// 这里只是 App 内的轻量渐变示意，不占 BLE 带宽；真正在圆屏上逐帧渲染的是固件 drawBgFrame()。
private struct DynamicBgDial: View {
    let style: Int
    let on: Bool
    let night: Bool
    let speedIdx: Int
    @State private var phase: Double = 0
    private let ticker = Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()

    private var mult: Double { [1.0, 1.8, 2.6][min(max(speedIdx, 0), 2)] }
    private var warm: Color {
        night ? Color(red: 1.00, green: 0.76, blue: 0.36) : Color(red: 0.60, green: 0.41, blue: 0.10)
    }
    private var cool: Color {
        night ? Color(red: 0.28, green: 0.48, blue: 0.75) : Color(red: 0.22, green: 0.31, blue: 0.49)
    }
    private var violet: Color {
        night ? Color(red: 0.49, green: 0.34, blue: 0.75) : Color(red: 0.39, green: 0.25, blue: 0.46)
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: night
                ? [Color(red: 0.03, green: 0.04, blue: 0.06), Color(red: 0.08, green: 0.10, blue: 0.15)]
                : [Color(red: 0.90, green: 0.90, blue: 0.88), Color(red: 0.98, green: 0.98, blue: 0.95)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            if on && style > 0 {
                glow(index: 0, color: warm, radius: 40, orbit: 0.18)
                glow(index: 1, color: cool, radius: 36, orbit: 0.22)
                glow(index: 2, color: violet, radius: 30, orbit: 0.15)
                styleOverlay
            }
        }
        .onReceive(ticker) { _ in phase += 0.2 * mult }
    }

    private func glow(index: Int, color: Color, radius: CGFloat, orbit: Double) -> some View {
        let a = phase * (0.30 + Double(index) * 0.11) + Double(index) * 2.1
        return RadialGradient(colors: [color.opacity(night ? 0.55 : 0.30), Color.clear],
                              center: UnitPoint(x: 0.5 + orbit * cos(a), y: 0.5 + orbit * sin(a)),
                              startRadius: 1, endRadius: radius)
            .blur(radius: 3)
    }

    @ViewBuilder
    private var styleOverlay: some View {
        if style == 1 {                                  // 呼吸金纹：整片明暗起伏
            warm.opacity(0.10 + 0.10 * (0.5 + 0.5 * sin(phase * 2.0)))
        } else if style == 3 {                           // 星尘粒子：几个缓慢漂移的亮点
            ForEach(0..<9, id: \.self) { i in
                let a = phase * 0.22 + Double(i) * 0.7
                Circle()
                    .fill(warm.opacity(night ? 0.85 : 0.55))
                    .frame(width: 3, height: 3)
                    .position(x: 42 + 26 * cos(a + Double(i)),
                              y: 42 + 26 * sin(a * 0.8 + Double(i)))
            }
        } else if style == 4 {                           // 斜向光扫
            LinearGradient(colors: [Color.clear, warm.opacity(0.30), Color.clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .rotationEffect(.degrees(phase * 24))
        } else if style == 5 {                           // 同心涟漪
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .stroke(cool.opacity(night ? 0.45 : 0.30), lineWidth: 1.5)
                    .frame(width: CGFloat(28 + i * 18) + CGFloat(4 * sin(phase * 2 + Double(i))),
                           height: CGFloat(28 + i * 18) + CGFloat(4 * sin(phase * 2 + Double(i))))
            }
        } else if style == 6 {                           // 像素夜景：星月 + 楼群剪影 + 滚动虚线
            ZStack {
                ForEach(0..<14, id: \.self) { i in
                    Circle()
                        .fill(Color.white.opacity(i % 3 == 0 ? 0.85 : 0.40))
                        .frame(width: i % 4 == 0 ? 2.5 : 1.5, height: i % 4 == 0 ? 2.5 : 1.5)
                        .position(x: 8 + Double((i * 17) % 68), y: 6 + Double((i * 11) % 30))
                }
                // FO-220：原暖黄满圆改冷白弦月（亮盘 + 右上挖盘）
                Circle()
                    .fill(Color(red: 0.91, green: 0.95, blue: 0.98))
                    .frame(width: 8, height: 8)
                    .position(x: 60, y: 24)
                Circle()
                    .fill(Color(red: 0.05, green: 0.07, blue: 0.14))
                    .frame(width: 7, height: 7)
                    .position(x: 62.5, y: 22)
                ForEach(0..<11, id: \.self) { i in
                    let h = 12 + Double((i * 7) % 14)
                    Rectangle()
                        .fill(Color(red: 0.09, green: 0.13, blue: 0.29))
                        .frame(width: 7 + Double(i % 3) * 2, height: h)
                        .position(x: Double(i) * 8 + 4, y: 62 - h / 2)
                }
                Rectangle()
                    .fill(Color(red: 0.07, green: 0.09, blue: 0.18))
                    .frame(width: 84, height: 22)
                    .position(x: 42, y: 73)
                ForEach(0..<6, id: \.self) { i in
                    let dx = (phase * 8).truncatingRemainder(dividingBy: 16)
                    Rectangle()
                        .fill(Color(red: 0.94, green: 0.75, blue: 0.33))
                        .frame(width: 4, height: 1.5)
                        .position(x: Double(i) * 16 + 4 - dx, y: 70)
                }
            }
        } else if style == 7 {                           // 像素白天：太阳 + 飘云 + 玻璃反光楼群
            ZStack {
                LinearGradient(colors: [Color(red: 0.12, green: 0.29, blue: 0.45),
                                        Color(red: 0.61, green: 0.81, blue: 0.91)],
                               startPoint: .top, endPoint: .bottom)
                    .opacity(0.94)
                ForEach(0..<3, id: \.self) { i in
                    Capsule()
                        .fill(Color.white.opacity(0.85))
                        .frame(width: 14, height: 3)
                        .position(x: 16 + Double(i * 26) + 3 * sin(phase * 0.4 + Double(i)),
                                  y: 10 + Double(i * 9))
                }
                ForEach(0..<8, id: \.self) { i in
                    let a = Double(i) * Double.pi / 4
                    Capsule()
                        .fill(Color(red: 1.0, green: 0.93, blue: 0.72))
                        .frame(width: 3, height: 1.5)
                        .rotationEffect(.radians(a))
                        .position(x: 60 + 8 * cos(a), y: 24 + 8 * sin(a))
                }
                Circle()
                    .fill(Color(red: 1.0, green: 0.82, blue: 0.36))
                    .frame(width: 10, height: 10)
                    .position(x: 60, y: 24)
                ForEach(0..<11, id: \.self) { i in
                    let h = 12 + Double((i * 7) % 14)
                    Rectangle()
                        .fill(Color(red: 0.40, green: 0.57, blue: 0.69))
                        .frame(width: 7 + Double(i % 3) * 2, height: h)
                        .position(x: Double(i) * 8 + 4, y: 62 - h / 2)
                }
                Rectangle()
                    .fill(Color(red: 0.57, green: 0.64, blue: 0.69))
                    .frame(width: 84, height: 22)
                    .position(x: 42, y: 73)
                ForEach(0..<6, id: \.self) { i in
                    let dx = (phase * 8).truncatingRemainder(dividingBy: 16)
                    Rectangle()
                        .fill(Color.white.opacity(0.92))
                        .frame(width: 4, height: 1.5)
                        .position(x: Double(i) * 16 + 4 - dx, y: 70)
                }
            }
        } else if style == 8 {                           // 申花体育场白天
            ZStack {
                LinearGradient(colors: [Color(red: 0.45, green: 0.72, blue: 0.92),
                                        Color(red: 0.70, green: 0.88, blue: 0.98)],
                               startPoint: .top, endPoint: .bottom)
                Rectangle()
                    .fill(Color(red: 0.22, green: 0.28, blue: 0.42))
                    .frame(width: 84, height: 14)
                    .position(x: 42, y: 38)
                ForEach(0..<18, id: \.self) { i in
                    Circle()
                        .fill(i % 3 == 0 ? Color.red.opacity(0.85) : Color.blue.opacity(0.75))
                        .frame(width: 2.2, height: 2.2)
                        .position(x: 6 + Double(i) * 4.2, y: 34 + Double(i % 2))
                }
                Rectangle()
                    .fill(Color(red: 0.95, green: 0.95, blue: 0.97))
                    .frame(width: 84, height: 5)
                    .position(x: 42, y: 48)
                Rectangle()
                    .fill(Color(red: 0.28, green: 0.62, blue: 0.32))
                    .frame(width: 84, height: 34)
                    .position(x: 42, y: 68)
                ForEach(0..<7, id: \.self) { i in
                    let dx = (phase * 10).truncatingRemainder(dividingBy: 14)
                    Rectangle()
                        .fill(Color(red: 0.22, green: 0.52, blue: 0.26))
                        .frame(width: 84, height: 1.2)
                        .position(x: 42, y: 56 + Double(i) * 4)
                    Rectangle()
                        .fill(Color.white.opacity(0.55))
                        .frame(width: 6, height: 1)
                        .position(x: Double(i) * 14 + 4 - dx, y: 72)
                }
            }
        }
    }
}

/// 胎压区：前/后轮 + 缩小轮胎图 + 阈值 / 配对等完整字段。
struct DeviceTpmsSection: View {
    @ObservedObject var tpms = TpmsManager.shared
    /// 生产面默认隐藏「发送测试帧」；「我的 → 关于 → 调试」可打开
    var showTestFrame: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("胎压监测")
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(AppTheme.text)
            HStack(spacing: 10) {
                tireCard(label: "前轮", reading: tpms.front)
                tireCard(label: "后轮", reading: tpms.rear)
            }
            // 空态：明示非 GATT、等 ADV（对齐 mock 01）
            if tpms.front == nil && tpms.rear == nil {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundColor(AppTheme.accent)
                        .font(.subheadline)
                    Text("气嘴只在上电/压力变化/转动时广播 · 非 GATT 连接")
                        .font(.caption)
                        .foregroundColor(AppTheme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(AppTheme.accentSoft))
            }
            // LIVE / 扫描状态行（对齐 mock 02）
            HStack(spacing: 6) {
                if tpms.front != nil || tpms.rear != nil {
                    Text("LIVE")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(AppTheme.green)
                    Text("·").font(.caption2).foregroundColor(AppTheme.sub)
                    Text("已配对 \(tpms.pairedCount)/2")
                        .font(.caption.weight(.medium))
                        .foregroundColor(AppTheme.accent)
                } else {
                    Text(tpms.scanning ? "扫描中" : "未扫描")
                        .font(.caption)
                        .foregroundColor(AppTheme.sub)
                    Text("·").font(.caption2).foregroundColor(AppTheme.sub)
                    Text("未配对 \(tpms.pairedCount)/2")
                        .font(.caption.weight(.medium))
                        .foregroundColor(AppTheme.accent)
                }
                Spacer()
                // 0.16.2.134 诊断三件套：本心跳窗口内广播数 / 最近一次解出读数 / 最近一次发圆屏。
                // 直接区分「气嘴没广播」「iOS 没扫到」「没发出去」。
                VStack(alignment: .trailing, spacing: 2) {
                    Text("心跳 \(tpms.lastAdvs)")
                        .font(.caption2)
                        .foregroundColor(AppTheme.sub)
                    Text("收到 \(tpmsAgeText(tpms.lastAdvAt)) · 已发 \(tpmsAgeText(tpms.lastTpSendAt))")
                        .font(.caption2)
                        .foregroundColor(AppTheme.sub)
                }
            }
            CardView {
                tpmsThreshold("低压报警", value: tpms.lowKpa, unit: "kPa") {
                    tpms.lowKpa = max(100, tpms.lowKpa - 10)
                } up: {
                    tpms.lowKpa = min(300, tpms.lowKpa + 10)
                }
                tpmsThreshold("高温报警", value: tpms.highTemp, unit: "°C") {
                    tpms.highTemp = max(40, tpms.highTemp - 5)
                } up: {
                    tpms.highTemp = min(110, tpms.highTemp + 5)
                }
                Text("越限时读数标红；气嘴静止不广播时保持最后一次读数 · 高温默认 60°C 对齐圆屏")
                    .font(.caption2).foregroundColor(AppTheme.sub)
                tpmsPairRow("前轮气嘴", id: tpms.frontId)
                tpmsPairRow("后轮气嘴", id: tpms.rearId)
                HStack(spacing: 10) {
                    GlassChip(title: "重新配对", icon: "arrow.triangle.2.circlepath", tint: AppTheme.accent, compact: true) { tpms.startRepair() }
                    if showTestFrame {
                        GlassChip(title: "发送测试帧", foreground: AppTheme.sub, compact: true) { tpms.sendTest() }
                    }
                }
            }
        }
        .sheet(isPresented: $tpms.repairing) {
            TpmsRepairSheet()
        }
    }

    /// 诊断用的「多久以前」文案（胎压卡片右上角）
    private func tpmsAgeText(_ d: Date?) -> String {
        guard let d else { return "—" }
        let s = Int(Date().timeIntervalSince(d))
        if s < 1 { return "刚刚" }
        if s < 60 { return "\(s)s 前" }
        if s < 3600 { return "\(s / 60)m 前" }
        return ">1h"
    }

    private func tireCard(label: String, reading: TpmsManager.Reading?) -> some View {
        let status = tpms.status(reading)
        let warn = status.map { $0.0 != "正常" } ?? false
        let barText: String = {
            guard let r = reading else { return "--" }
            return String(format: "%.1f", Double(r.kpa) / 100.0)
        }()
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).font(.caption).foregroundColor(AppTheme.sub)
                Spacer()
                if let s = status {
                    Text(s.0)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(s.1)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(s.1.opacity(0.14)))
                }
            }
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    // 压力 / 温度 / 电量：三项并列展示（Reading 已有 kpa/tempC/battPct）
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(barText)
                            .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundColor(AppTheme.text)
                        if reading != nil {
                            Text("bar").font(.caption).foregroundColor(AppTheme.sub)
                        }
                    }
                    if let r = reading {
                        tpmsMetricRow(icon: "thermometer.medium", text: "\(r.tempC)°C")
                        tpmsMetricRow(icon: batterySymbol(r.battPct), text: "\(r.battPct)%")
                    } else {
                        Text("等待气嘴广播")
                            .font(.caption2).foregroundColor(AppTheme.sub)
                    }
                }
                Spacer(minLength: 0)
                Image("TireArt")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 44, height: 44)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(AppTheme.card))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(warn ? (status?.1.opacity(0.85) ?? Color.clear) : Color.clear,
                        lineWidth: warn ? 1.5 : 0)
        )
    }

    private func tpmsMetricRow(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2.weight(.semibold))
                .foregroundColor(AppTheme.sub)
                .frame(width: 14, alignment: .center)
            Text(text)
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundColor(AppTheme.text)
        }
    }

    private func batterySymbol(_ pct: Int) -> String {
        switch pct {
        case 75...100: return "battery.100"
        case 50..<75: return "battery.50"
        case 25..<50: return "battery.25"
        default: return "battery.0"
        }
    }

    private func tpmsThreshold(_ label: String, value: Int, unit: String,
                               down: @escaping () -> Void, up: @escaping () -> Void) -> some View {
        HStack {
            Text(label).foregroundColor(AppTheme.text)
            Spacer()
            // 视觉仍 28；contentShape ≥44 对齐 mock 03 / polish P0
            Button(action: down) {
                Text("−").font(.subheadline.weight(.semibold))
                    .foregroundColor(AppTheme.text)
                    .frame(width: 28, height: 28)
                    .background(Capsule().fill(AppTheme.sunken))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
            Text("\(value) \(unit)")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(AppTheme.text)
                .frame(minWidth: 74)
            Button(action: up) {
                Text("+").font(.subheadline.weight(.semibold))
                    .foregroundColor(AppTheme.text)
                    .frame(width: 28, height: 28)
                    .background(Capsule().fill(AppTheme.sunken))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }

    private func tpmsPairRow(_ label: String, id: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(id.isEmpty ? AppTheme.stroke : AppTheme.green).frame(width: 6, height: 6)
            Text(label).font(.subheadline).foregroundColor(AppTheme.text)
            if !id.isEmpty {
                Text("\(id.prefix(8))…").font(.caption2).foregroundColor(AppTheme.sub)
            }
            Spacer()
            Text(id.isEmpty ? "未配对" : "已配对")
                .font(.caption)
                .foregroundColor(id.isEmpty ? AppTheme.sub : AppTheme.green)
        }
    }
}

/// 重新配对胎压气嘴：弹窗列出扫描到的气嘴，用户手动指定前轮/后轮，避免前后轮分不清。
struct TpmsRepairSheet: View {
    @ObservedObject private var tpms = TpmsManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            List {
                Section {
                    repairStep(1, "触发气嘴广播", "上电瞬间 / 按下气嘴 / 转动车轮")
                    repairStep(2, "点选前后轮", "选择要绑定的轮位")
                    repairStep(3, "完成", "检查指定状态并完成配对")
                } header: { Text("操作说明") }

                Section {
                    if tpms.candidates.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.title2)
                                .foregroundColor(AppTheme.sub)
                            Text("目前没有检测到气嘴信号")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(AppTheme.text)
                            Text("请触发气嘴广播后重试（非 GATT 连接 · 等 ADV）")
                                .font(.caption)
                                .foregroundColor(AppTheme.sub)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    } else {
                        ForEach(tpms.candidates) { c in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("气嘴 \(c.id.prefix(8))…").font(.subheadline).foregroundColor(AppTheme.text)
                                    Spacer()
                                    Text("\(c.rssi) dBm").font(.caption2).foregroundColor(AppTheme.sub)
                                }
                                Text("\(String(format: "%.1f", Double(c.reading.kpa) / 100.0)) bar · \(c.reading.tempC)°C · 电量 \(c.reading.battPct)%")
                                    .font(.caption).foregroundColor(AppTheme.sub)
                                HStack(spacing: 10) {
                                    Button { tpms.assignFront(c.id) } label: {
                                        Text("设为前轮")
                                            .frame(maxWidth: .infinity)
                                            .frame(minHeight: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(tpms.frontId == c.id ? AppTheme.green : AppTheme.accent)
                                    Button { tpms.assignRear(c.id) } label: {
                                        Text("设为后轮")
                                            .frame(maxWidth: .infinity)
                                            .frame(minHeight: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(tpms.rearId == c.id ? AppTheme.green : AppTheme.accent)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                } header: {
                    Text(tpms.candidates.isEmpty
                         ? "候选气嘴列表"
                         : "检测到的气嘴（\(tpms.candidates.count)）")
                }

                Section {
                    HStack {
                        Text("前轮").foregroundColor(AppTheme.text)
                        Spacer()
                        Text(tpms.frontId.isEmpty ? "未指定" : "已指定")
                            .foregroundColor(tpms.frontId.isEmpty ? AppTheme.sub : AppTheme.accent)
                            .fontWeight(tpms.frontId.isEmpty ? .regular : .semibold)
                    }
                    HStack {
                        Text("后轮").foregroundColor(AppTheme.text)
                        Spacer()
                        Text(tpms.rearId.isEmpty ? "未指定" : "已指定")
                            .foregroundColor(tpms.rearId.isEmpty ? AppTheme.sub : AppTheme.accent)
                            .fontWeight(tpms.rearId.isEmpty ? .regular : .semibold)
                    }
                } header: { Text("指定状态") }
            }
            .navigationTitle("重新配对胎压气嘴")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { tpms.cancelRepair() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { tpms.cancelRepair() }
                        .disabled(tpms.frontId.isEmpty || tpms.rearId.isEmpty)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func repairStep(_ n: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)")
                .font(.caption.weight(.bold))
                .foregroundColor(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(AppTheme.accent))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundColor(AppTheme.text)
                Text(detail).font(.caption).foregroundColor(AppTheme.sub)
            }
        }
        .padding(.vertical, 2)
    }
}

/// musicA.53 / 0.16.2.51：中央槽「组合」预制卡。预览与 CSP 同帧（正立、主体放大）。
struct DeviceCenterSpriteCard: View {
    var embedded = false
    @ObservedObject var csp = CenterSpriteBridge.shared
    @ObservedObject var ble = BleLink.shared

    var body: some View {
        Group {
            if embedded { core } else { CardView { core } }
        }
    }

    private var core: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("组合动画")
                .font(.body.weight(.semibold))
                .foregroundColor(AppTheme.text)
            Text("固件内置 · 16 组合 · 选择即生效 · 无需 BLE 推送")
                .font(.caption2)
                .foregroundColor(AppTheme.sub)
                .fixedSize(horizontal: false, vertical: true)

            Text("小人").font(.caption).foregroundColor(AppTheme.sub)
            HStack(spacing: 8) {
                ForEach(CenterSpriteGender.allCases) { g in
                    Button { csp.setGender(g) } label: {
                        Text(g.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(csp.gender == g ? .white : AppTheme.text)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(csp.gender == g ? AppTheme.accent : AppTheme.sunken)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("车型").font(.caption).foregroundColor(AppTheme.sub)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()),
                                GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(CenterSpriteVehicle.allCases) { v in
                    Button { csp.setVehicle(v) } label: {
                        Text(v.title)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(csp.vehicle == v ? .white : AppTheme.text)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(csp.vehicle == v ? AppTheme.accent : AppTheme.sunken)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("双态预览").font(.caption).foregroundColor(AppTheme.sub)
            HStack(spacing: 12) {
                previewRing(csp.previewSleep, title: "未连接 · 瞌睡+Zzz")
                previewRing(csp.previewChase, title: "已连接 · 挥手")
            }

            if !csp.status.isEmpty {
                Text(csp.status).font(.caption).foregroundColor(AppTheme.sub)
            }

            Button { csp.pushToDevice() } label: {
                Text("应用到圆屏")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(csp.hasFrames && ble.isReady ? AppTheme.accent : AppTheme.accent.opacity(0.45)))
            }
            .buttonStyle(.plain)
            .disabled(!csp.hasFrames || csp.transferring || !ble.isReady)

            if csp.hasFrames || csp.pushed {
                Button { csp.clear() } label: {
                    Text("恢复默认组合")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(AppTheme.sub)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(AppTheme.sunken.opacity(0.6)))
                }
                .buttonStyle(.plain)
                .disabled(csp.transferring)
            }
        }
    }

    private func previewRing(_ img: UIImage?, title: String) -> some View {
        let side: CGFloat = 132
        return VStack(spacing: 6) {
            ZStack {
                Circle().fill(Color.black).frame(width: side, height: side)
                if let img {
                    Image(uiImage: img)
                        .resizable()
                        .interpolation(.none)
                        .scaledToFill()
                        .frame(width: side, height: side)
                        .clipShape(Circle())
                } else {
                    Text("—").foregroundColor(AppTheme.sub)
                }
            }
            Text(title).font(.caption2).foregroundColor(AppTheme.sub)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}
