import SwiftUI
import CoreLocation

enum IndependentMode: String, CaseIterable, Identifiable {
    case motorcycle="摩托车", bicycle="非机动车"
    var id: String { rawValue }
}

final class IndependentPlanner: ObservableObject {
    /// 0.16.2.182：首页选中海外地址后跳转本页面时预填的起终点（本机内存，消费一次即清）
    struct Pending { let start: MotorPoint?; let end: MotorPoint }
    static var pending: Pending?
    @Published var start: MotorPoint?
    @Published var end: MotorPoint?
    @Published var vias: [MotorPoint]=[]
    @Published var routes: [MotorRoute]=[]
    @Published var selected=0
    @Published var busy=false
    @Published var message=""
    private var generation=UUID()
    private var task: Task<Void,Never>?
    func invalidate() { generation=UUID();task?.cancel();task=nil;routes=[];selected=0;busy=false }
    func plan(_ mode: IndependentMode) {
        guard !WebMotorSession.shared.running,!NaviBridge.shared.navigating,!NaviBridge.shared.cruising else { message="请先结束当前导航或巡航";return }
        let overseas = Settings.shared.overseasNav
        // 国外导航：Apple 免 key；Google 只查自己的 key；国内链路仍要求高德 key（原逻辑不动）。
        if !overseas {
            guard !Settings.shared.keysMissing else { message="请先在地图 Key 页面填写自己的高德 iOS Key";return }
        } else if Settings.shared.overseasProvider == .google && Settings.shared.googleKeyInUse.isEmpty {
            message="请先在 Key 设置页填写 Google Maps API Key";return
        }
        let origin: MotorPoint
        if let start=start { origin=start }
        else {
            guard let fix=LocationService.shared.location,fix.horizontalAccuracy>=0,fix.horizontalAccuracy<=100,abs(fix.timestamp.timeIntervalSinceNow)<15 else { message="当前位置尚未就绪，请等待定位或手动选择起点";LocationService.shared.start();return }
            // 国外源用 WGS-84 直通；国内维持 wgs→gcj（原逻辑一行不动）。
            let g = overseas ? (lat: fix.coordinate.latitude, lng: fix.coordinate.longitude)
                             : MapGeo.wgsToGcj(fix.coordinate.latitude,fix.coordinate.longitude)
            origin=MotorPoint(lat:g.lat,lng:g.lng,name:"我的位置")
        }
        guard let end=end else { message="请选择目的地";return }
        invalidate();let token=generation
        let request=MotorRequest(start:origin,end:end,vias:vias,bicycle:mode == .bicycle)
        busy=true;message="正在规划\(mode.rawValue)路线…"
        task=Task { @MainActor [weak self] in
            do {
                let result=try await MotorRoutes.load(request)
                guard let self=self,self.generation==token,!Task.isCancelled else { return }
                self.routes=result;self.selected=0;self.busy=false
                self.message="已找到 \(result.count) 条路线，请选择方案"
            } catch {
                guard let self=self,self.generation==token,!Task.isCancelled else { return }
                self.busy=false;self.message=error.localizedDescription
            }
        }
    }
}

struct PlacePickerView: View {
    let title: String
    let choose: (MotorPoint)->Void
    @StateObject private var search=SearchService()
    @State private var query=""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            List {
                HStack {
                    TextField("搜索地点或地址",text:$query).submitLabel(.search).onSubmit{search.search(query)}
                    GlassChip(title: "搜索", icon: "magnifyingglass", tint: ContentView.pink, foreground: ContentView.pink, compact: true){search.search(query)}
                }
                if !search.status.isEmpty {
                    HStack(spacing:6){
                        Image(systemName:"exclamationmark.circle").foregroundColor(AppTheme.warningText)
                        Text(search.status).font(.footnote).foregroundColor(AppTheme.warningText)
                    }
                }
                ForEach(search.results) { p in
                    Button {
                        choose(MotorPoint(lat:p.lat,lng:p.lng,name:p.name));dismiss()
                    } label: {
                        VStack(alignment:.leading,spacing:4){
                            Text(p.name).foregroundColor(AppTheme.text)
                            Text(p.address).font(.caption).foregroundColor(ContentView.sub)
                        }.frame(maxWidth:.infinity,minHeight:AppTheme.minTouch,alignment:.leading)
                    }
                    .accessibilityElement(children:.combine)
                    .accessibilityLabel("\(p.name)，\(p.address)")
                }
                // 0.16.2.220（UI-10）：无查询显示历史 + 占位引导，不再白屏；
                // 有查询无结果给空状态文案
                if search.results.isEmpty && query.isEmpty {
                    if History.shared.placesOV.isEmpty {
                        VStack(alignment:.leading,spacing:8){
                            Image(systemName:"mappin.and.ellipse").font(.title2).foregroundColor(ContentView.sub)
                            Text("搜索海外地点，或从最近去过里选").font(.footnote).foregroundColor(ContentView.sub)
                            Text("试试带城市名，如「东京 银座」").font(.caption).foregroundColor(ContentView.sub)
                        }.padding(.vertical,12)
                    } else {
                        Text("最近去过").font(.caption).foregroundColor(ContentView.sub)
                        ForEach(History.shared.placesOV) { p in
                            Button{choose(MotorPoint(lat:p.lat,lng:p.lng,name:p.name));dismiss()} label:{
                                HStack{Text(p.name).foregroundColor(AppTheme.text);Spacer()}
                                    .frame(maxWidth:.infinity,minHeight:AppTheme.minTouch,alignment:.leading)
                            }
                        }
                    }
                } else if search.results.isEmpty && !query.isEmpty && search.status.isEmpty {
                    Label("没找到，试试带城市名",systemImage:"magnifyingglass")
                        .font(.footnote).foregroundColor(ContentView.sub)
                }
            }.navigationTitle(title).toolbar{ToolbarItem(placement:.cancellationAction){Button("取消"){dismiss()}}}
        }
    }
}

struct MotorLoginView: View {
    @StateObject private var browser=MotorBrowser()
    let page: URL?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            VStack {
                Text("仅在登录或验证时打开网页。登录保存在本机，正常规划可直接在 App 完成。").font(.caption).padding()
                MotorBrowserView(browser:browser)
                Text(browser.status).font(.caption)
            }.navigationTitle("高德登录／验证").toolbar{ToolbarItem(placement:.confirmationAction){Button("完成"){dismiss()}}}
        }.onAppear{if let page=page {browser.web.load(URLRequest(url:page))}}
    }
}

struct IndependentPlannerView: View {
    @StateObject private var model=IndependentPlanner()
    @ObservedObject var guide=WebMotorSession.shared
    @ObservedObject var settings=Settings.shared
    @State private var mode: IndependentMode
    let forFitnessCycling: Bool
    @State private var pick: Int? // 0 origin, 1 destination, 2 via
    @State private var login=false
    @State private var loaded=false
    @Environment(\.dismiss) private var dismiss
    init(mode: IndependentMode, forFitnessCycling: Bool = false) {
        _mode=State(initialValue: forFitnessCycling ? .bicycle : mode)
        self.forFitnessCycling = forFitnessCycling
    }
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    // 0.16.2.243：「选路线骑行」锁定健身骑行视图，隐藏摩托切换并明确提示圆屏联动
                    if forFitnessCycling {
                        HStack(spacing: 8) {
                            Image(systemName: "figure.outdoor.cycle")
                                .font(.headline)
                                .foregroundColor(AppTheme.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(settings.overseasNav ? "海外健身路线骑行 · \(settings.overseasProvider.label)" : "健身路线骑行")
                                    .font(.headline).foregroundColor(AppTheme.text)
                                Text("开始或模拟后，圆屏自动切入三页健身码表并联动 Watch 心率")
                                    .font(.caption).foregroundColor(ContentView.sub)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AppTheme.green.opacity(0.12)))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.green.opacity(0.35), lineWidth: 0.9))
                    } else if !settings.overseasNav {
                        // 0.16.2.220（UI-12）：海外态隐藏摩托车/非机动车分段
                        // （海外源只有机动车算路，非机动车必失败）
                        Picker("出行方式",selection:$mode){ForEach(IndependentMode.allCases){Text($0.rawValue).tag($0)}}.pickerStyle(.segmented)
                            .onChange(of:mode){_ in model.invalidate();model.message=""}
                    } else {
                        HStack(spacing:8){
                            Image(systemName:"globe").foregroundColor(AppTheme.accent)
                            Text("海外导航 · \(settings.overseasProvider.label)").font(.headline).foregroundColor(AppTheme.text)
                            Spacer()
                        }
                        .accessibilityElement(children:.combine)
                    }
                    CardView {
                        // 起终点选择行：透明玻璃条（控制层浮在卡片上）
                        Button{pick=0}label:{
                            Label(model.start?.name.isEmpty == false ? model.start!.name : "我的位置（点此更改起点）",systemImage:"location")
                                .font(.subheadline.weight(.semibold)).foregroundColor(AppTheme.text)
                                .frame(maxWidth:.infinity,alignment:.leading)
                                .padding(.horizontal,14).padding(.vertical,11)
                                .liquidGlass(Capsule(), tint: AppTheme.cyan.opacity(0.16), interactive: true)
                                .contentShape(Capsule())
                        }.buttonStyle(.plain)
                        if model.start != nil {GlassChip(title: "使用当前位置", icon: "location.fill", foreground: ContentView.sub, compact: true){model.start=nil;model.invalidate()}}
                        Divider()
                        Button{pick=1}label:{
                            Label(model.end?.name.isEmpty == false ? model.end!.name : "输入目的地",systemImage:"mappin.and.ellipse")
                                .font(.subheadline.weight(.semibold)).foregroundColor(AppTheme.text)
                                .frame(maxWidth:.infinity,alignment:.leading)
                                .padding(.horizontal,14).padding(.vertical,11)
                                .liquidGlass(Capsule(), tint: AppTheme.pink.opacity(0.16), interactive: true)
                                .contentShape(Capsule())
                        }.buttonStyle(.plain)
                        // 摩托车 / 非机动车同一套途经点控件（最多 3 个）；非机动车走分段骑行算路后拼接
                        ForEach(model.vias.indices,id:\.self){i in HStack{Text("途经 \(i+1)：\(model.vias[i].name)").font(.caption).foregroundColor(ContentView.sub);Spacer();GlassChip(title: "移除", icon: "trash", tint: AppTheme.red, foreground: AppTheme.red, compact: true){model.vias.remove(at:i);model.invalidate()}}}
                        if model.vias.count<3 {GlassChip(title: "添加途经点", icon: "plus", tint: ContentView.cyan, foreground: ContentView.cyan, compact: true){pick=2}}
                        if settings.overseasNav && settings.overseasProvider == .apple && !model.vias.isEmpty {
                            Text("Apple 地图逐段规划途经点，每段取第一条路线").font(.caption).foregroundColor(ContentView.sub)
                        }
                        GlassButton(title: model.busy ? "正在规划…" : (forFitnessCycling ? "规划骑行路线" : (settings.overseasNav ? "规划海外路线" : "规划\(mode.rawValue)路线")), icon: "arrow.triangle.swap", style: .prominent, tint: forFitnessCycling ? AppTheme.green : ContentView.pink, enabled: !model.busy && model.end != nil) { model.plan(settings.overseasNav ? .motorcycle : mode) }
                    }
                    if !model.message.isEmpty {Text(model.message).font(.footnote).foregroundColor(ContentView.sub)}
                    // UI-12：海外态不显示高德登录入口
                    if !settings.overseasNav && mode == .motorcycle {GlassChip(title: "高德登录／验证", icon: "person.badge.key", tint: ContentView.cyan, compact: true){login=true}}
                    if let route=model.routes.indices.contains(model.selected) ? model.routes[model.selected] : nil {
                        Group {
                            if settings.overseasNav {
                                OverseasMotorMap(route:route,position:nil,overview:true)
                            } else {
                                MotorMap(route:route,position:nil,overview:true)
                            }
                        }.frame(height:260).clipShape(RoundedRectangle(cornerRadius:AppTheme.radiusCard,style:.continuous))
                        ForEach(Array(model.routes.enumerated()),id:\.offset){i,r in
                            let selected = model.selected == i
                            Button{model.selected=i}label:{
                                HStack(spacing:12){
                                    Image(systemName:selected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size:22))
                                        .foregroundColor(selected ? AppTheme.accent : ContentView.sub)
                                    VStack(alignment:.leading,spacing:3){
                                        HStack(spacing:6){
                                            Text("方案 \(i+1) · \(NaviBridge.durText(r.seconds))").font(.headline).foregroundColor(AppTheme.text).monospacedDigit()
                                            if r.hasTolls {
                                                Text("含收费").font(.caption2.weight(.semibold)).foregroundColor(AppTheme.warningText)
                                                    .padding(.horizontal,6).padding(.vertical,2)
                                                    .background(Capsule().fill(Color.orange.opacity(0.16)))
                                            }
                                            if !r.trafficSegments.isEmpty {
                                                Text("实时路况").font(.caption2.weight(.semibold)).foregroundColor(ContentView.cyan)
                                                    .padding(.horizontal,6).padding(.vertical,2)
                                                    .background(Capsule().fill(ContentView.cyan.opacity(0.16)))
                                            }
                                        }
                                        Text(r.routeName.isEmpty ? NaviBridge.distText(r.totalMeters) : "\(NaviBridge.distText(r.totalMeters)) · \(r.routeName)")
                                            .font(.caption).foregroundColor(ContentView.sub).lineLimit(1).monospacedDigit()
                                        if let adv = r.advisories.first, !adv.isEmpty {
                                            HStack(spacing:4){
                                                Image(systemName:"exclamationmark.triangle.fill").font(.caption2).foregroundColor(AppTheme.warningText)
                                                Text(adv).font(.caption).foregroundColor(AppTheme.warningText).lineLimit(2)
                                            }
                                        }
                                    }
                                    Spacer(minLength:0)
                                }
                                .padding(.horizontal,14).padding(.vertical,10)
                                .frame(maxWidth:.infinity,minHeight:64,alignment:.leading)
                                .background(RoundedRectangle(cornerRadius:AppTheme.radiusControl,style:.continuous)
                                    .fill(selected ? AppTheme.accentSoft : ContentView.card))
                                .overlay(RoundedRectangle(cornerRadius:AppTheme.radiusControl,style:.continuous)
                                    .stroke(selected ? AppTheme.accent : Color.clear,lineWidth:2))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children:.combine)
                            .accessibilityLabel("方案 \(i+1)，\(NaviBridge.durText(r.seconds))，\(NaviBridge.distText(r.totalMeters))\(selected ? "，已选中" : "")")
                            .accessibilityAddTraits(selected ? [.isButton,.isSelected] : .isButton)
                        }
                        HStack(spacing: 12) {
                            GlassButton(title: forFitnessCycling ? "开始路线骑行" : "开始导航", icon: forFitnessCycling ? "figure.outdoor.cycle" : "location.fill", style: .prominent, tint: forFitnessCycling ? AppTheme.green : ContentView.pink, enabled: !model.busy){begin(route,false)}
                            GlassButton(title: forFitnessCycling ? "模拟骑行" : "模拟导航", icon: "play.fill", style: .tinted, tint: forFitnessCycling ? AppTheme.green : AppTheme.accent, enabled: !model.busy){begin(route,true)}
                        }
                    }
                    Text(settings.overseasNav
                         ? "路线由\(settings.overseasProvider.label)规划；沿途红绿灯/限速/加油站来自 OpenStreetMap。"
                         : (mode == .motorcycle ? "路线由高德摩托车网页服务规划；登录或验证过期时按上方入口处理。" : "使用高德 iOS SDK 非机动车规划，路线不会交给驾车导航引擎。"))
                        .font(.caption).foregroundColor(ContentView.sub)
                }.padding(16)
            }            .background(ContentView.bg).navigationTitle(forFitnessCycling ? "选路线骑行" : (settings.overseasNav ? "海外路线" : "\(mode.rawValue)路线"))
                .toolbar{ToolbarItem(placement:.cancellationAction){Button(forFitnessCycling ? "返回健身" : "返回首页"){dismiss()}}}
        }.foregroundColor(AppTheme.text).tint(ContentView.pink)
        .sheet(isPresented:Binding(get:{pick != nil},set:{if !$0{pick=nil}})){
            PlacePickerView(title:pick==0 ? "选择起点" : pick==2 ? "选择途经点" : "选择目的地"){point in
                if pick==0{model.start=point}else if pick==2{model.vias.append(point)}else{model.end=point}
                model.invalidate();pick=nil
            }
        }
        .sheet(isPresented:$login){MotorLoginView(page:nil)}
        .onAppear{
            guard !loaded else{return};loaded=true
            // 0.16.2.182：首页选中海外地址跳转而来——用预填起终点自动规划（国外源走 Apple/Google 算路）
            if let pending=IndependentPlanner.pending {
                IndependentPlanner.pending=nil
                model.start=pending.start;model.end=pending.end
                // 国外不考虑摩托：国外源下 motorcycle 也走机动车算路（IndependentPlanner.plan 内按 overseas 分流）
                // start 允许为 nil（用户没设起点）——plan 内部会自动用当前定位；只校验目的地有效即可。
                if pending.end.lat.isFinite,pending.end.lng.isFinite { model.plan(mode) }
                return
            }
            if let route=guide.route,route.request.bicycle == (mode == .bicycle),!guide.running {
                model.start=route.request.start;model.end=route.request.end;model.vias=route.request.vias;model.routes=[route]
            }
        }
    }
    private func begin(_ route:MotorRoute,_ simulate:Bool){
        guard !NaviBridge.shared.navigating,!NaviBridge.shared.cruising,!guide.running else{model.message="请先结束当前导航或巡航";return}
        History.shared.add(SearchService.Place(name:route.request.end.name,address:"",lat:route.request.end.lat,lng:route.request.end.lng))
        guide.start(route, simulate: simulate, fitnessCycling: forFitnessCycling)
    }
}

struct IndependentNavigationView: View {
    @ObservedObject var guide=WebMotorSession.shared
    @ObservedObject var settings=Settings.shared
    @ObservedObject var metadata=WebRouteMetadata.shared
    @ObservedObject var osm=OverseasOsmMetadata.shared
    @ObservedObject private var cycling = CyclingSession.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmExit=false
    /// 跟车头向上；用户捏合/拖动后暂停，约 7 秒空闲自动恢复（类高德）
    @State private var follow=true
    @State private var resumeWork: DispatchWorkItem?
    // 0.16.2.220（UI-13）：关键数字跟随动态字号缩放，不写死字号
    @ScaledMetric(relativeTo: .largeTitle) private var turnFontSize: CGFloat = 40
    @ScaledMetric(relativeTo: .title) private var speedFontSize: CGFloat = 32
    @ScaledMetric(relativeTo: .largeTitle) private var arrowFontSize: CGFloat = 48
    private static let followIdleSeconds: TimeInterval = 7
    var body: some View {
        ZStack(alignment:.top){
            if let route=guide.route {
                Group {
                    if settings.overseasNav {
                        // 高德没有海外底图：国外导航手机端改用系统 MapKit。
                        // 0.16.2.186：Apple Maps 风格（蓝色路线 + 3D 跟车视角）
                        OverseasMotorMap(
                            route: route,
                            position: guide.position,
                            overview: guide.overview,
                            heading: guide.headingDegrees,
                            follow: follow && !guide.overview,
                            onUserCameraChange: { userBrokeFollow() },
                            appleStyle: true
                        )
                    } else {
                        MotorMap(
                            route: route,
                            position: guide.position,
                            overview: guide.overview,
                            heading: guide.headingDegrees,
                            follow: follow && !guide.overview,
                            onUserCameraChange: { userBrokeFollow() }
                        )
                    }
                }.ignoresSafeArea()
            }
            VStack(spacing:12){
                // 0.16.2.220（UI-6）：转向卡合并「之后」与加油站为卡内一行小字，
                // 不再三条堆叠吃地图；箭头 48pt 与距离同基线，距离 40pt monospacedDigit
                VStack(alignment:.leading,spacing:8){
                    HStack(alignment:.center,spacing:16){
                        Image(systemName:arrow)
                            .font(.system(size:arrowFontSize,weight:.bold))
                            .foregroundColor(ContentView.pink)
                            .frame(width:58)
                            .accessibilityHidden(true)
                        VStack(alignment:.leading,spacing:4){
                            Text(NaviBridge.distText(guide.turnMetres))
                                .font(.system(size:turnFontSize,weight:.heavy))
                                .monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.7)
                            Text(guide.instruction).font(.headline).lineLimit(2)
                            if settings.overseasNav, !guide.currentRoad.isEmpty, !guide.instruction.contains(guide.currentRoad) {
                                Text(guide.currentRoad).font(.subheadline.weight(.semibold)).foregroundColor(ContentView.cyan).lineLimit(1)
                            }
                        }
                        Spacer(minLength:0)
                    }
                    // 状态行只在异常时显示（偏航/弱信号/重算），正常导航不占一行
                    if guide.status.contains("偏离") || guide.status.contains("弱") || guide.status.contains("重算") || guide.status.contains("失败") {
                        HStack(spacing:6){
                            Image(systemName:"exclamationmark.triangle.fill").font(.caption).foregroundColor(AppTheme.warningText)
                            Text(guide.status).font(.caption.weight(.semibold)).foregroundColor(AppTheme.warningText).lineLimit(1)
                        }
                    }
                    if settings.overseasNav, !guide.overview,
                       (!guide.nextInstruction.isEmpty || !osm.nextFuelText.isEmpty) {
                        Divider()
                        HStack(spacing:6){
                            if !guide.nextInstruction.isEmpty {
                                Text("之后 \(NaviBridge.distText(guide.nextTurnMetres)) · \(guide.nextInstruction)")
                                    .font(.footnote).foregroundColor(ContentView.sub).lineLimit(1)
                            }
                            if !guide.nextInstruction.isEmpty && !osm.nextFuelText.isEmpty {
                                Text("·").font(.footnote).foregroundColor(ContentView.sub)
                            }
                            if !osm.nextFuelText.isEmpty {
                                Image(systemName:"fuelpump.fill").font(.caption).foregroundColor(ContentView.cyan)
                                Text(osm.nextFuelText).font(.footnote).foregroundColor(AppTheme.text).lineLimit(1)
                            }
                            Spacer(minLength:0)
                        }
                        .accessibilityElement(children:.combine)
                    }
                }
                .padding(18)
                .liquidGlass(RoundedRectangle(cornerRadius: AppTheme.radiusHUD, style: .continuous))
                .accessibilityElement(children:.combine)
                .accessibilityLabel("\(NaviBridge.distText(guide.turnMetres))，\(guide.instruction)")
                if guide.fitnessCyclingActive && cycling.isActive {
                    HStack(spacing: 10) {
                        HStack(spacing: 4) {
                            Image(systemName: "heart.fill")
                                .font(.caption.weight(.bold))
                                .foregroundColor(cycling.watchHrFresh && cycling.liveHr > 0 ? cycling.hrZone.color : ContentView.sub)
                            Text(cycling.watchHrFresh && cycling.liveHr > 0 ? "\(cycling.liveHr) \(cycling.hrZone.shortName)" : "--")
                                .font(.caption.weight(.bold).monospacedDigit())
                        }
                        if cycling.liveCadence > 0 {
                            Text("\(cycling.liveCadence)rpm")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundColor(AppTheme.chartCyan)
                        } else if cycling.kcal >= 1 {
                            Text("\(Int(cycling.kcal.rounded()))kcal")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundColor(.orange)
                        }
                        Text(String(format: "%+.1f%%", cycling.gradePct))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundColor(cycling.gradePct >= 3 ? .orange : AppTheme.text)
                        Text(String(format: "%.2fkm", cycling.distanceM / 1000.0))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundColor(AppTheme.green)
                        Spacer(minLength: 4)
                        Button {
                            cycling.setRoundCyclingPage((cycling.currentRoundPage + 1) % 4)
                        } label: {
                            let names = ["码表", "曲线", "地图", "音乐"]
                            Text("圆屏:\(names[min(3, max(0, cycling.currentRoundPage))])")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(AppTheme.green, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                CyclingSession.shared.showLiveScreen = true
                            }
                        } label: {
                            Text("大码表")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(AppTheme.text)
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(AppTheme.card, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .liquidGlass(Capsule(), tint: AppTheme.green.opacity(0.18))
                }
                Spacer()
                // 底部卡：速度 / 剩余 / ETA 一行三列 + 控制行（钮高 48，戴手套可按）
                VStack(spacing:12){
                    HStack(alignment:.firstTextBaseline,spacing:12){
                        VStack(alignment:.leading,spacing:1){
                            Text("\(guide.speed)").font(.system(size:speedFontSize,weight:.bold)).monospacedDigit()
                            Text("km/h").font(.caption).foregroundColor(ContentView.sub)
                        }
                        Spacer()
                        VStack(alignment:.center,spacing:1){
                            Text(NaviBridge.distText(guide.remaining)).font(.title3.weight(.bold)).monospacedDigit()
                            Text("剩余").font(.caption).foregroundColor(ContentView.sub)
                        }
                        Spacer()
                        VStack(alignment:.trailing,spacing:1){
                            Text(NaviBridge.durText(guide.remainingSeconds)).font(.title3.weight(.bold)).monospacedDigit()
                            if settings.overseasNav {
                                let etaText: String = {
                                    let fm = DateFormatter()
                                    fm.dateFormat = "HH:mm"
                                    return fm.string(from: Date().addingTimeInterval(TimeInterval(guide.remainingSeconds)))
                                }()
                                Text("预计 \(etaText) 到达").font(.caption).foregroundColor(ContentView.sub).monospacedDigit()
                            } else {
                                Text("预计用时").font(.caption).foregroundColor(ContentView.sub)
                            }
                        }
                    }
                    .accessibilityElement(children:.combine)
                    .accessibilityLabel("速度 \(guide.speed) 公里每小时，剩余 \(NaviBridge.distText(guide.remaining))，约 \(NaviBridge.durText(guide.remainingSeconds))")
                    if !metadata.status.isEmpty {Text(metadata.status).font(.caption).foregroundColor(ContentView.sub)}
                    HStack(spacing:12){
                        navControlButton(title: guide.overview ? "回到跟随" : "看全程",
                                         icon: guide.overview ? "location.fill" : "map") {
                            guide.overview.toggle()
                            if !guide.overview { resumeFollowNow() }
                        }
                        navControlButton(title: settings.voiceMuted ? "取消静音" : "静音",
                                         icon: settings.voiceMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                         tinted: settings.voiceMuted) {
                            settings.voiceMuted.toggle()
                            if settings.voiceMuted { Speech.shared.stopNow() }
                        }
                        navControlButton(title: guide.fitnessCyclingActive ? "返回健身" : "返回设置", icon: guide.fitnessCyclingActive ? "figure.outdoor.cycle" : "gearshape") { dismiss() }
                    }
                    if guide.simulation {
                        HStack(spacing:12){
                            navControlButton(title: guide.paused ? "继续" : "暂停",
                                             icon: guide.paused ? "play.fill" : "pause.fill", tinted: true) {
                                guide.paused.toggle()
                            }
                            navControlButton(title: "\(guide.speed) km/h", icon: "speedometer") {
                                if guide.fitnessCyclingActive {
                                    guide.speed = guide.speed < 25 ? 25 : (guide.speed < 35 ? 35 : (guide.speed < 48 ? 48 : 18))
                                } else {
                                    guide.speed = guide.speed == 60 ? 120 : guide.speed == 120 ? 180 : 60
                                }
                            }
                        }
                    }
                    Button{confirmExit=true} label:{
                        Label(guide.fitnessCyclingActive ? "结束骑行" : "结束导航", systemImage: "stop.fill")
                            .font(.headline)
                            .foregroundColor(AppTheme.red)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .background(Color.clear.liquidGlass(Capsule(), tint: AppTheme.red.opacity(0.12), interactive: true))
                    .accessibilityLabel(guide.fitnessCyclingActive ? "结束骑行" : "结束导航")
                }.padding(18).liquidGlass(RoundedRectangle(cornerRadius: AppTheme.radiusHUD, style: .continuous))
            }.padding(16)
            if guide.arrived {
                VStack(spacing:18){
                    Text("已到达目的地").font(.title.bold()).foregroundColor(AppTheme.text)
                    GlassChip(title: cycling.pendingFinishRide != nil ? "查看骑行总结" : "返回首页", icon: cycling.pendingFinishRide != nil ? "checkmark.circle.fill" : "house.fill", tint: cycling.pendingFinishRide != nil ? AppTheme.green : ContentView.pink, foreground: cycling.pendingFinishRide != nil ? AppTheme.green : ContentView.pink, frosted: true){
                        guide.arrived = false
                        dismiss()
                    }
                }
                .padding(30).liquidGlass(RoundedRectangle(cornerRadius: AppTheme.radiusHUD, style: .continuous)).frame(maxHeight:.infinity)
            }
        }.foregroundColor(AppTheme.text).tint(ContentView.pink)
        .alert(guide.fitnessCyclingActive ? "结束本次路线骑行？" : "结束导航？", isPresented:$confirmExit){
            Button("结束", role:.destructive){
                let needFinish = guide.fitnessCyclingActive && !guide.simulation
                guide.stop(sendCancel: true, triggerCyclingFinish: false)
                guide.arrived = false
                if needFinish && CyclingSession.shared.isActive {
                    CyclingSession.shared.freezeForFinish()
                }
                dismiss()
            }
            Button(guide.fitnessCyclingActive ? "继续骑行" : "继续导航", role:.cancel){}
        }
        .onChange(of: guide.dismissRequested) { req in
            if req {
                guide.dismissRequested = false
                dismiss()
            }
        }
        .onDisappear { resumeWork?.cancel(); resumeWork = nil }
    }
    /// 导航页控制钮（UI-6/7）：高 48pt，整钮可点，戴手套可按
    private func navControlButton(title: String, icon: String, tinted: Bool = false,
                                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(tinted ? AppTheme.pink : AppTheme.text)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background(Color.clear.liquidGlass(Capsule(), tint: tinted ? AppTheme.pink.opacity(0.16) : nil, interactive: true))
        .accessibilityLabel(title)
    }
    private func userBrokeFollow() {
        guard !guide.overview else { return }
        follow = false
        resumeWork?.cancel()
        let work = DispatchWorkItem {
            guide.overview = false
            follow = true
        }
        resumeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.followIdleSeconds, execute: work)
    }
    private func resumeFollowNow() {
        resumeWork?.cancel(); resumeWork = nil
        follow = true
    }
    private var arrow:String {
        switch guide.turnDirection {case "L":return "arrow.turn.up.left";case "R":return "arrow.turn.up.right";case "SL":return "arrow.up.left";case "SR":return "arrow.up.right";case "U":return "arrow.uturn.down";default:return "arrow.up"}
    }
}
