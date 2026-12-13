import SwiftUI

/// 版本：跟随 App 版本（见 Config.swift，iOS v0.7 新增）
///
/// 地图与天气服务配置页：Key 只保存在这台手机上。
/// 缺少地图所需 Key 时自动提示；和风天气可选，保存后即可使用。
struct KeySetupView: View {
    @ObservedObject var settings = Settings.shared
    @Environment(\.dismiss) private var dismiss
    @State private var amapIn = Settings.shared.amapKey
    @State private var tdtIn = Settings.shared.tdtKey
    @State private var googleIn = Settings.shared.googleKey
    @State private var tnavIn = Settings.shared.tnavKey
    @State private var copied = false

    private var bundleID: String { Bundle.main.bundleIdentifier ?? "" }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("高德用于搜索、导航；默认圆屏底图也走高德。选地图来源「天地图」时用 vec_w 瓦片，选「卫星图」风格时用 img_w。和风天气用于圆屏天气。Key 只保存在这台手机上，勿提交到仓库。")
                        .font(.subheadline).foregroundColor(ContentView.sub)

                    // 高德
                    CardView {
                        HStack {
                            Text("高德 Key").foregroundColor(AppTheme.text).bold()
                            Text("必填").font(.caption).foregroundColor(ContentView.pink)
                            Spacer()
                            Text(Settings.mask(settings.amapKeyInUse)).font(.caption).foregroundColor(ContentView.sub)
                        }
                        Text("不填的话搜索、导航、巡航都用不了").font(.caption).foregroundColor(ContentView.sub)
                        step(1, "打开高德开放平台，用手机号注册并完成实名认证")
                        step(2, "控制台 →「应用管理」→「我的应用」→「创建新应用」，再点「添加 Key」")
                        step(3, "服务平台选「iOS 平台」，安全码（Bundle ID）填下面这个：")
                        HStack {
                            Text(bundleID).font(.system(.callout, design: .monospaced)).foregroundColor(ContentView.cyan)
                                .textSelection(.enabled)
                            Spacer()
                            GlassChip(title: copied ? "已复制" : "复制", icon: copied ? "checkmark" : "doc.on.doc", tint: ContentView.pink, foreground: ContentView.pink, compact: true) {
                                UIPasteboard.general.string = bundleID
                                copied = true
                            }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(ContentView.bg))
                        step(4, "把生成的 Key 复制，粘贴到下面")
                        keyField("粘贴高德 Key", text: $amapIn)
                        Link(destination: URL(string: "https://console.amap.com/dev/key/app")!) {
                            Label("打开高德开放平台", systemImage: "safari").font(.subheadline).foregroundColor(ContentView.cyan)
                        }
                    }

                    // 天地图：地图来源「天地图」vec_w + 风格「卫星图」img_w
                    CardView {
                        HStack {
                            Text("天地图 Key").foregroundColor(AppTheme.text).bold()
                            Text("天地图/卫星图必填").font(.caption).foregroundColor(ContentView.pink)
                            Spacer()
                            Text(Settings.mask(settings.tdtKeyInUse)).font(.caption).foregroundColor(ContentView.sub)
                        }
                        Text("圆屏设置 → 小地图 → 地图来源选「天地图」时用 vec_w；风格选「卫星图」时用 img_w。未填 Key 时取图会报「没填天地图 key」。")
                            .font(.caption).foregroundColor(ContentView.sub)
                        step(1, "打开天地图官网，注册开发者账号并实名")
                        step(2, "控制台 →「创建新应用」，应用类型选「服务端」（浏览器 Key 会被拒）")
                        step(3, "把应用的 Key 复制，粘贴到下面（只存本机 UserDefaults `key_tdt`）")
                        keyField("粘贴天地图 Key", text: $tdtIn)
                        Link(destination: URL(string: "https://console.tianditu.gov.cn/")!) {
                            Label("打开天地图控制台", systemImage: "safari").font(.subheadline).foregroundColor(ContentView.cyan)
                        }
                    }

                    // 国外导航：Google Maps API Key（Apple 源免 key）
                    CardView {
                        HStack {
                            Text("Google Maps API Key").foregroundColor(AppTheme.text).bold()
                            Text("国外/Google 源必填").font(.caption).foregroundColor(ContentView.pink)
                            Spacer()
                            Text(Settings.mask(settings.googleKeyInUse)).font(.caption).foregroundColor(ContentView.sub)
                        }
                        Text("国外导航选 Google 源时用：算路线（Routes API）+ 底图截图（Static Maps API）+ 搜地点（Places API）。Apple 源不需要这个 Key。")
                            .font(.caption).foregroundColor(ContentView.sub)
                        step(1, "Google Cloud 控制台创建项目并启用 Routes API、Static Maps API、Places API (New)（需绑定结算卡）")
                        step(2, "「凭据」→「创建凭据」→「API 密钥」")
                        step(3, "把 Key 复制粘贴到下面（只存本机 UserDefaults `key_google`）")
                        keyField("粘贴 Google Maps API Key", text: $googleIn)
                        Link(destination: URL(string: "https://console.cloud.google.com/google/maps-apis/credentials")!) {
                            Label("打开 Google Cloud 凭据页", systemImage: "safari").font(.subheadline).foregroundColor(ContentView.cyan)
                        }
                    }

                    // 腾讯：红绿灯读秒（TencentNavKit 骑行静默导航）
                    CardView {
                        HStack {
                            Text("腾讯 Key").foregroundColor(AppTheme.text).bold()
                            Text("红绿灯读秒").font(.caption).foregroundColor(ContentView.pink)
                            Spacer()
                            Text(Settings.mask(settings.tnavKeyInUse)).font(.caption).foregroundColor(ContentView.sub)
                        }
                        Text("导航开始后在后台静默跑一个腾讯骑行导航会话，把前方路口红绿灯读秒推给手表。不填就没有读秒显示，其他功能不受影响。")
                            .font(.caption).foregroundColor(ContentView.sub)
                        step(1, "lbs.qq.com 注册（个人开发者）并完成实名认证")
                        step(2, "控制台 →「应用管理」→ 创建应用 →「添加 Key」，勾选「WebServiceAPI」和「iOS SDK」")
                        step(3, "把 Key 复制粘贴到下面（只存本机 UserDefaults `key_tnav`）")
                        keyField("粘贴腾讯 Key", text: $tnavIn)
                        Link(destination: URL(string: "https://lbs.qq.com/dev/console/application/mine")!) {
                            Label("打开腾讯位置服务控制台", systemImage: "safari").font(.subheadline).foregroundColor(ContentView.cyan)
                        }
                    }

                    CardView {
                        WeatherSettingsView()
                    }

                    GlassButton(title: "保存地图 Key", icon: "checkmark.seal", style: .prominent, tint: ContentView.pink) { save() }
                    GlassChip(title: "以后再说", foreground: ContentView.sub) { dismiss() }
                        .frame(maxWidth: .infinity)
                }
                .padding(16)
            }
            .background(ContentView.bg.ignoresSafeArea())
            .navigationTitle("Key 设置")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func step(_ n: Int, _ t: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)").font(.caption.bold()).foregroundColor(.black)
                .frame(width: 18, height: 18).background(Circle().fill(ContentView.cyan))
            Text(t).font(.footnote).foregroundColor(AppTheme.text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func keyField(_ placeholder: String, text: Binding<String>) -> some View {
        HStack {
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .foregroundColor(AppTheme.text)
                .disableAutocorrection(true)
                .textInputAutocapitalization(.never)
            GlassChip(title: "粘贴", icon: "doc.on.clipboard", tint: ContentView.cyan, foreground: ContentView.cyan, compact: true) { if let s = UIPasteboard.general.string { text.wrappedValue = s.trimmingCharacters(in: .whitespacesAndNewlines) } }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(ContentView.bg))
    }
    private func save() {
        let oldAmap = settings.amapKeyInUse, oldTdt = settings.tdtKeyInUse, oldGoogle = settings.googleKeyInUse
        let oldTnav = settings.tnavKeyInUse
        settings.amapKey = amapIn
        settings.tdtKey = tdtIn
        settings.googleKey = googleIn
        settings.tnavKey = tnavIn
        if settings.amapKeyInUse != oldAmap { settings.applyAmapKey() }     // 马上生效，不用重启
        if settings.tdtKeyInUse != oldTdt || settings.googleKeyInUse != oldGoogle { MapFeeder.shared.resetChunk() }
        if settings.tnavKeyInUse != oldTnav { TencentLightBridge.shared.resetActivation() }
        dismiss()
    }
}
